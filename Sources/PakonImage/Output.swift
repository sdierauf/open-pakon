import Foundation
import Accelerate
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

public typealias TiffTag = (tag: UInt16, type: UInt16, count: UInt32, value: Data)

public enum Output {
    @inline(__always)
    public static func ifdLen(_ n: Int) -> Int {
        2 + 12 * n + 4
    }

    public static func ifdEntries(_ tags: [TiffTag], dataAt: Int) -> ([[UInt8]], Data) {
        var extra = Data()
        var entries: [[UInt8]] = []
        entries.reserveCapacity(tags.count)
        for (tag, ty, count, v) in tags {
            var e = [UInt8](repeating: 0, count: 12)
            let tLE = tag.littleEndian
            let tyLE = ty.littleEndian
            let cLE = count.littleEndian
            withUnsafeBytes(of: tLE) { e[0] = $0[0]; e[1] = $0[1] }
            withUnsafeBytes(of: tyLE) { e[2] = $0[0]; e[3] = $0[1] }
            withUnsafeBytes(of: cLE) { e[4] = $0[0]; e[5] = $0[1]; e[6] = $0[2]; e[7] = $0[3] }
            if v.count > 4 {
                let offLE = UInt32(dataAt + extra.count).littleEndian
                withUnsafeBytes(of: offLE) { e[8] = $0[0]; e[9] = $0[1]; e[10] = $0[2]; e[11] = $0[3] }
                extra.append(v)
                if extra.count % 2 == 1 { extra.append(0) }
            } else {
                for i in 0..<v.count { e[8 + i] = v[i] }
            }
            entries.append(e)
        }
        return (entries, extra)
    }

    public static func pushIfd(_ out: inout Data, entries: [[UInt8]]) {
        let cntLE = UInt16(entries.count).littleEndian
        withUnsafeBytes(of: cntLE) { out.append(contentsOf: $0) }
        for e in entries { out.append(contentsOf: e) }
        out.append(contentsOf: [0, 0, 0, 0])
    }

    private static func s15Fixed16(_ v: Double) -> Int32 {
        Int32((v * 65536.0).rounded())
    }

    private static func iccXyzTag(_ xyz: [Int32]) -> Data {
        var b = Data("XYZ \0\0\0\0".utf8)
        for v in xyz {
            let be = v.bigEndian
            withUnsafeBytes(of: be) { b.append(contentsOf: $0) }
        }
        return b
    }

    private static func iccDescTag(_ ascii: String) -> Data {
        let asciiData = Data((ascii + "\0").utf8)
        var b = Data("desc\0\0\0\0".utf8)
        let lenBE = UInt32(asciiData.count).bigEndian
        withUnsafeBytes(of: lenBE) { b.append(contentsOf: $0) }
        b.append(asciiData)
        b.append(Data(repeating: 0, count: 8 + 2 + 1 + 67))
        return b
    }

    private static func iccTextTag(_ ascii: String) -> Data {
        var b = Data("text\0\0\0\0".utf8)
        b.append(contentsOf: (ascii + "\0").utf8)
        return b
    }

    private static func iccSrgbCurvTag() -> Data {
        let n = 41
        var b = Data("curv\0\0\0\0".utf8)
        let nBE = UInt32(n).bigEndian
        withUnsafeBytes(of: nBE) { b.append(contentsOf: $0) }
        for i in 0..<n {
            let s = Double(i) / Double(n - 1)
            let lin = s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
            let v = UInt16(min(max((lin * 65535.0).rounded(), 0.0), 65535.0)).bigEndian
            withUnsafeBytes(of: v) { b.append(contentsOf: $0) }
        }
        return b
    }

    private static func iccGamma18CurvTag() -> Data {
        var b = Data("curv\0\0\0\0".utf8)
        let oneBE = UInt32(1).bigEndian
        let gBE = UInt16(0x01CD).bigEndian
        withUnsafeBytes(of: oneBE) { b.append(contentsOf: $0) }
        withUnsafeBytes(of: gBE) { b.append(contentsOf: $0) }
        return b
    }

    private static func assembleIccProfile(desc: String, wtpt: [Int32], r: [Int32], g: [Int32], b: [Int32], trc: Data) -> Data {
        let descTag = iccDescTag(desc)
        let cprtTag = iccTextTag("Public Domain")
        let wtptTag = iccXyzTag(wtpt)
        let rXyz = iccXyzTag(r), gXyz = iccXyzTag(g), bXyz = iccXyzTag(b)

        var out = Data()
        func appendBE32(_ v: UInt32) {
            let be = v.bigEndian
            withUnsafeBytes(of: be) { out.append(contentsOf: $0) }
        }
        func appendBE16(_ v: UInt16) {
            let be = v.bigEndian
            withUnsafeBytes(of: be) { out.append(contentsOf: $0) }
        }
        appendBE32(0) // size
        appendBE32(0) // CMM
        appendBE32(0x0210_0000) // ICC v2.1.0
        out.append(contentsOf: "mntrRGB XYZ ".utf8)
        for v: UInt16 in [2026, 1, 1, 0, 0, 0] { appendBE16(v) }
        out.append(contentsOf: "acsp".utf8)
        out.append(Data(repeating: 0, count: 4 + 4 + 4 + 4 + 8 + 4))
        appendBE32(0x0000_F6D6)
        appendBE32(0x0001_0000)
        appendBE32(0x0000_D32D)
        out.append(Data(repeating: 0, count: 4 + 16 + 28))

        let tagCount = 9
        let dataStart = 128 + 4 + tagCount * 12
        var body = Data()
        var entries: [(String, UInt32, UInt32)] = []
        func pushData(_ payload: Data) -> (UInt32, UInt32) {
            let off = UInt32(dataStart + body.count)
            body.append(payload)
            while body.count % 4 != 0 { body.append(0) }
            return (off, UInt32(payload.count))
        }
        for (sig, payload) in [("desc", descTag), ("cprt", cprtTag), ("wtpt", wtptTag), ("rXYZ", rXyz), ("gXYZ", gXyz), ("bXYZ", bXyz)] {
            let (o, s) = pushData(payload)
            entries.append((sig, o, s))
        }
        let (trcO, trcS) = pushData(trc)
        entries.append(("rTRC", trcO, trcS))
        entries.append(("gTRC", trcO, trcS))
        entries.append(("bTRC", trcO, trcS))

        appendBE32(UInt32(tagCount))
        for (sig, off, sz) in entries {
            out.append(contentsOf: sig.utf8)
            appendBE32(off)
            appendBE32(sz)
        }
        out.append(body)

        let totalBE = UInt32(out.count).bigEndian
        withUnsafeBytes(of: totalBE) { out.replaceSubrange(0..<4, with: $0) }
        return out
    }

    public static let srgbIccProfile: Data = assembleIccProfile(
        desc: "sRGB IEC61966-2.1",
        wtpt: [0x0000_F351, 0x0001_0000, 0x0001_16CC],
        r: [0.43607, 0.22250, 0.01393].map(s15Fixed16),
        g: [0.38515, 0.71688, 0.09710].map(s15Fixed16),
        b: [0.14308, 0.06062, 0.71417].map(s15Fixed16),
        trc: iccSrgbCurvTag()
    )

    public static let prophotoIccProfile: Data = assembleIccProfile(
        desc: "ProPhoto RGB (ROMM)",
        wtpt: [0x0000_F6D6, 0x0001_0000, 0x0000_D32D],
        r: [0.79767, 0.28804, 0.00000].map(s15Fixed16),
        g: [0.13519, 0.71188, 0.00000].map(s15Fixed16),
        b: [0.03134, 0.00009, 0.82491].map(s15Fixed16),
        trc: iccGamma18CurvTag()
    )

    private static func shortLE(_ v: UInt16) -> Data {
        var x = v.littleEndian
        return Data(bytes: &x, count: 2)
    }

    private static func shortsLE(_ vs: [UInt16]) -> Data {
        var d = Data(capacity: vs.count * 2)
        for v in vs { d.append(shortLE(v)) }
        return d
    }

    private static func longLE(_ v: UInt32) -> Data {
        var x = v.littleEndian
        return Data(bytes: &x, count: 4)
    }

    private static func longsLE(_ vs: [UInt32]) -> Data {
        var d = Data(capacity: vs.count * 4)
        for v in vs { d.append(longLE(v)) }
        return d
    }

    private static func asciiZ(_ s: String) -> Data {
        var d = Data(s.utf8)
        d.append(0)
        return d
    }

    private static func tiff16Header(pic: Picture16, film: FilmInfo?, icc: Data?) -> Data {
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
        tags.append((273, 4, 1, longLE(0)))
        tags.append((277, 3, 1, shortLE(spp)))
        tags.append((278, 4, 1, longLE(UInt32(h))))
        tags.append((279, 4, 1, longLE(UInt32(pixelBytes))))
        tags.append((284, 3, 1, shortLE(1)))
        if let f = film {
            let x = FilmMetadata.xmp(film: f)
            tags.append((700, 1, UInt32(x.count), x))
        }
        if let icc = icc, !icc.isEmpty {
            tags.append((34675, 7, UInt32(icc.count), icc))
        }

        let ifdAt = 8
        var (entries, extra) = ifdEntries(tags, dataAt: ifdAt + ifdLen(tags.count))
        let stripAt = UInt32(ifdAt + ifdLen(tags.count) + extra.count)
        if let k = tags.firstIndex(where: { $0.tag == 273 }) {
            let sLE = longLE(stripAt)
            for i in 0..<4 { entries[k][8 + i] = sLE[i] }
        }
        var out = Data([0x49, 0x49, 0x2A, 0x00])
        out.append(longLE(UInt32(ifdAt)))
        pushIfd(&out, entries: entries)
        out.append(extra)
        return out
    }

    private static func appendTiff16Pixels(to fh: FileHandle, pic: Picture16) throws {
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

    public static func tiff16Bytes(pic: Picture16, film: FilmInfo? = nil) -> Data {
        let icc: Data? = if case .rgb = pic { srgbIccProfile } else { nil }
        return tiff16Bytes(pic: pic, film: film, icc: icc)
    }

    public static func tiff16BytesRaw(pic: Picture16, film: FilmInfo? = nil) -> Data {
        tiff16Bytes(pic: pic, film: film, icc: nil)
    }

    public static func tiff16Bytes(pic: Picture16, film: FilmInfo?, icc: Data?) -> Data {
        var out = tiff16Header(pic: pic, film: film, icc: icc)
        switch pic {
        case .rgb(let im):
            im.data.withUnsafeBytes { out.append(contentsOf: $0) }
        case .grey(let p):
            p.data.withUnsafeBytes { out.append(contentsOf: $0) }
        }
        return out
    }

    public static func writeTiff16(url: URL, pic: Picture16, film: FilmInfo? = nil) throws {
        let icc: Data? = if case .rgb = pic { srgbIccProfile } else { nil }
        try writeTiff16(url: url, pic: pic, film: film, icc: icc)
    }

    public static func writeTiff16Raw(url: URL, pic: Picture16, film: FilmInfo? = nil) throws {
        try writeTiff16(url: url, pic: pic, film: film, icc: nil)
    }

    public static func writeTiff16(url: URL, pic: Picture16, film: FilmInfo?, icc: Data?) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }
        try fh.write(contentsOf: tiff16Header(pic: pic, film: film, icc: icc))
        try appendTiff16Pixels(to: fh, pic: pic)
    }

    public static func readTiff16RGB(url: URL) throws -> ImageU16 {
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
              let n = u16At(ifd).map(Int.init) else { throw bad() }

        var w: Int?, h: Int?, off: Int?, spp: Int?
        for k in 0..<n {
            let e = ifd + 2 + 12 * k
            guard let tag = u16At(e), let ty = u16At(e + 2), let val = u32At(e + 8) else { throw bad() }
            let val16 = u16At(e + 8) ?? 0
            switch tag {
            case 256: w = Int(ty == 3 ? UInt32(val16) : val)
            case 257: h = Int(ty == 3 ? UInt32(val16) : val)
            case 273: off = Int(val)
            case 277: spp = Int(val16)
            default: break
            }
        }
        guard let width = w, let height = h, let stripOff = off, spp == 3 else { throw bad() }
        let sampleCount = width * height * 3
        guard stripOff + sampleCount * 2 <= b.count else { throw bad() }
        var out = ImageU16(rows: height, cols: width, channels: 3)
        b.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: stripOff)
            _ = out.data.withUnsafeMutableBytes { dst in
                memcpy(dst.baseAddress!, src, sampleCount * 2)
            }
        }
        return out
    }

    @inline(__always)
    private static func linearToProphoto(_ lIn: Float) -> UInt16 {
        let l = min(max(lIn, 0.0), 1.0)
        let s: Float = l < (1.0 / 512.0) ? 16.0 * l : pow(l, 1.0 / 1.8)
        return UInt16(min(max((s * 65535.0).rounded(), 0.0), 65535.0))
    }

    public static func nlpNegative(raw: ImageU16, negmat: Matrix3x10?, base: [Double]?) -> ImageU16 {
        let openGate: Float = 64300.0
        let openSpan: Float = 64000.0
        let baseHeadroom: Float = 0.95
        let baseOk = base.flatMap { b in (b.count >= 3 && b.prefix(3).allSatisfy { $0 > 4000.0 && $0 < 64000.0 }) ? b : nil }
        var out = ImageU16(rows: raw.rows, cols: raw.cols, channels: 3)
        let h = raw.rows, w = raw.cols

        if let m = negmat {
            let (refRaw, scale): ([Float], Float) = baseOk.map { ([Float($0[0]), Float($0[1]), Float($0[2])], baseHeadroom) } ?? ([openGate, openGate, openGate], 1.0)
            let dRef = refRaw.map(Colour.densityExact)
            let rpdRef = (0..<3).map { c in Colour.poly(m[c], dRef[0], dRef[1], dRef[2]) }
            out.data.withUnsafeMutableBufferPointer { dst in
                parallelRows(h) { y in
                    let off = y * w * 3
                    for x in 0..<w {
                        let p = off + 3 * x
                        let d0 = Colour.densityExact(Float(raw.data[p]))
                        let d1 = Colour.densityExact(Float(raw.data[p + 1]))
                        let d2 = Colour.densityExact(Float(raw.data[p + 2]))
                        for c in 0..<3 {
                            let dCal = (Colour.poly(m[c], d0, d1, d2) - rpdRef[c]) / 1000.0
                            let t = min(max(scale * pow(10.0, -dCal), 0.0), 1.0)
                            dst[p + c] = linearToProphoto(t)
                        }
                    }
                }
            }
        } else {
            let (denom, scale): ([Float], Float) = baseOk.map {
                ([Float($0[0]) - rawBlack, Float($0[1]) - rawBlack, Float($0[2]) - rawBlack], baseHeadroom)
            } ?? ([openSpan, openSpan, openSpan], 1.0)
            out.data.withUnsafeMutableBufferPointer { dst in
                parallelRows(h) { y in
                    let off = y * w * 3
                    for x in 0..<w {
                        let p = off + 3 * x
                        for c in 0..<3 {
                            let t = min(max(scale * (Float(raw.data[p + c]) - rawBlack) / denom[c], 0.0), 1.0)
                            dst[p + c] = linearToProphoto(t)
                        }
                    }
                }
            }
        }
        return out
    }

    public static func writeNlpTiff16(url: URL, raw: ImageU16, negmat: Matrix3x10?, base: [Double]?, film: FilmInfo?) throws {
        let prepared = nlpNegative(raw: raw, negmat: negmat, base: base)
        try writeTiff16(url: url, pic: .rgb(prepared), film: film, icc: prophotoIccProfile)
    }

    private static let pakonToCameraDensity: [[Double]] = [
        [0.5011, 0.1671, -0.0107],
        [0.1666, 0.4723, 0.1775],
        [-0.0184, -0.0710, 1.0227],
    ]

    private static let cmPakonCamD65: [Double] = [
        1.5885, -0.3118, -0.1819,
        -0.4282, 1.3041, 0.0946,
        -0.1258, 0.2979, 0.7547,
    ]

    private static let cmProphotoD65: [Double] = [
        1.4032, -0.2231, -0.1016,
        -0.5263, 1.4817, 0.0170,
        -0.0112, 0.0182, 0.9114,
    ]

    public static func pakonCameraDngPixels(raw: ImageU16, base: [Double]?, c41: Bool, redScale: Double) -> ImageU16 {
        let openSpan = 64000.0
        let baseHeadroom = 0.95
        let sr = (redScale.isFinite && redScale > 0.0) ? redScale : 1.0
        let baseOk = base.flatMap { b in (b.count >= 3 && b.prefix(3).allSatisfy { $0 > 4000.0 && $0 < 64000.0 }) ? b : nil }
        let (denom, scale): ([Double], Double) = baseOk.map {
            ([$0[0] - Double(rawBlack), $0[1] - Double(rawBlack), $0[2] - Double(rawBlack)], baseHeadroom)
        } ?? ([openSpan, openSpan, openSpan], 1.0)

        var out = ImageU16(rows: raw.rows, cols: raw.cols, channels: 3)
        let h = raw.rows, w = raw.cols
        let rb = Double(rawBlack)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w * 3
                for x in 0..<w {
                    let p = off + 3 * x
                    if c41 {
                        let d0 = sr * log10(denom[0] / max(Double(raw.data[p]) - rb, 1.0))
                        let d1 = log10(denom[1] / max(Double(raw.data[p + 1]) - rb, 1.0))
                        let d2 = log10(denom[2] / max(Double(raw.data[p + 2]) - rb, 1.0))
                        for c in 0..<3 {
                            let row = pakonToCameraDensity[c]
                            let dc = row[0] * d0 + row[1] * d1 + row[2] * d2
                            let t = min(max(scale * pow(10.0, -dc), 0.0), 1.0)
                            dst[p + c] = UInt16(min(max((t * 65535.0).rounded(), 0.0), 65535.0))
                        }
                    } else {
                        for c in 0..<3 {
                            let t = min(max(scale * (Double(raw.data[p + c]) - rb) / denom[c], 0.0), 1.0)
                            dst[p + c] = UInt16(min(max((t * 65535.0).rounded(), 0.0), 65535.0))
                        }
                    }
                }
            }
        }
        return out
    }

    private static func dngSrats(_ vals: [Double]) -> Data {
        var d = Data(capacity: vals.count * 8)
        for v in vals {
            let num = Int32((v * 10000.0).rounded()).littleEndian
            let den = Int32(10000).littleEndian
            withUnsafeBytes(of: num) { d.append(contentsOf: $0) }
            withUnsafeBytes(of: den) { d.append(contentsOf: $0) }
        }
        return d
    }

    private static func dngRats(_ vals: [Double]) -> Data {
        var d = Data(capacity: vals.count * 8)
        for v in vals {
            let num = UInt32(max((v * 10000.0).rounded(), 0.0)).littleEndian
            let den = UInt32(10000).littleEndian
            withUnsafeBytes(of: num) { d.append(contentsOf: $0) }
            withUnsafeBytes(of: den) { d.append(contentsOf: $0) }
        }
        return d
    }

    private static func linearDngHeader(w: Int, h: Int, c41: Bool, film: FilmInfo?) -> Data {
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
        tags.append((339, 3, 3, shortsLE([1, 1, 1])))
        if let f = film {
            let x = FilmMetadata.xmp(film: f)
            tags.append((700, 1, UInt32(x.count), x))
        }
        tags.append((50706, 1, 4, Data([1, 4, 0, 0])))
        tags.append((50707, 1, 4, Data([1, 1, 0, 0])))
        let ucm = asciiZ("Kodak Pakon F-135+"); tags.append((50708, 2, UInt32(ucm.count), ucm))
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

        tags.sort { $0.tag < $1.tag }
        let ifdAt = 8
        var (entries, extra) = ifdEntries(tags, dataAt: ifdAt + ifdLen(tags.count))
        let stripAt = UInt32(ifdAt + ifdLen(tags.count) + extra.count)
        if let k = tags.firstIndex(where: { $0.tag == 273 }) {
            let sLE = longLE(stripAt)
            for i in 0..<4 { entries[k][8 + i] = sLE[i] }
        }
        var out = Data([0x49, 0x49, 0x2A, 0x00])
        out.append(longLE(UInt32(ifdAt)))
        pushIfd(&out, entries: entries)
        out.append(extra)
        return out
    }

    public static func linearDngBytes(raw: ImageU16, base: [Double]?, c41: Bool, redScale: Double, film: FilmInfo?) -> Data {
        let prepared = pakonCameraDngPixels(raw: raw, base: base, c41: c41, redScale: redScale)
        var out = linearDngHeader(w: prepared.cols, h: prepared.rows, c41: c41, film: film)
        prepared.data.withUnsafeBytes { out.append(contentsOf: $0) }
        return out
    }

    public static func writeLinearDng(url: URL, raw: ImageU16, base: [Double]?, c41: Bool, redScale: Double, film: FilmInfo?) throws {
        let prepared = pakonCameraDngPixels(raw: raw, base: base, c41: c41, redScale: redScale)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }
        try fh.write(contentsOf: linearDngHeader(w: prepared.cols, h: prepared.rows, c41: c41, film: film))
        try appendTiff16Pixels(to: fh, pic: .rgb(prepared))
    }

    public static func pakonF135DcpBytes() -> Data {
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

    public static func writePakonF135Dcp(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pakonF135DcpBytes().write(to: url, options: .atomic)
    }

    public static func writePlanarRaw(url: URL, rgb: ImageU16) throws {
        guard rgb.channels == 3 else {
            throw PakonImageError.message("\(url.path): a planar raw needs RGB, not \(rgb.channels) channels")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }
        let h = rgb.rows, w = rgb.cols
        try fh.write(contentsOf: longsLE([16, UInt32(w), UInt32(h), 48]))
        var plane = [UInt16](repeating: 0, count: w * h)
        for k in 0..<3 {
            for y in 0..<h {
                for x in 0..<w {
                    let v = Float(rgb[y, x, k] &- 0)
                    let val = min(max(((v - rawBlack) / 4.0).rounded(), 0.0), 16383.0)
                    plane[y * w + x] = UInt16(val)
                }
            }
            try plane.withUnsafeBytes { raw in
                try fh.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none))
            }
        }
    }

    public static func cgImage(fromRGB8 img: ImageU8) -> CGImage? {
        let h = img.rows, w = img.cols, ch = img.channels
        guard w > 0, h > 0, (ch == 1 || ch == 3) else { return nil }
        let colorSpace: CGColorSpace = ch == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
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

    public static func jpegBytes(img: ImageU8, quality: Int = 92, film: FilmInfo? = nil) throws -> Data {
        guard let cg = cgImage(fromRGB8: img) else {
            throw PakonImageError.message("failed to create CGImage for JPEG")
        }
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
        let isColour = img.channels == 3
        if !isColour && film == nil {
            return baseData
        }
        return injectJpegMetadata(baseData, film: film, icc: isColour ? srgbIccProfile : nil)
    }

    private static func injectJpegMetadata(_ jpeg: Data, film: FilmInfo?, icc: Data?) -> Data {
        guard jpeg.count >= 2, jpeg[0] == 0xFF, jpeg[1] == 0xD8 else { return jpeg }
        func segment(_ marker: UInt8, _ payload: Data) -> Data {
            var seg = Data([0xFF, marker])
            let len = UInt16(min(payload.count + 2, 65535)).bigEndian
            withUnsafeBytes(of: len) { seg.append(contentsOf: $0) }
            seg.append(payload)
            return seg
        }
        var out = Data([0xFF, 0xD8])
        // Preserve JFIF APP0 if present right at byte 2
        var bodyStart = 2
        if jpeg.count >= 6 && jpeg[2] == 0xFF && jpeg[3] == 0xE0 {
            let app0Len = Int(UInt16(jpeg[4]) << 8 | UInt16(jpeg[5]))
            let end = 4 + app0Len
            if end <= jpeg.count {
                out.append(jpeg[2..<end])
                bodyStart = end
            }
        }
        if let f = film {
            out.append(segment(0xE1, FilmMetadata.exif(film: f)))
            var xmpPayload = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
            xmpPayload.append(FilmMetadata.xmp(film: f))
            out.append(segment(0xE1, xmpPayload))
        }
        if let icc = icc, !icc.isEmpty {
            var iccPayload = Data("ICC_PROFILE\0".utf8)
            iccPayload.append(contentsOf: [1, 1])
            iccPayload.append(icc)
            out.append(segment(0xE2, iccPayload))
        }
        out.append(jpeg[bodyStart..<jpeg.count])
        return out
    }

    public static func writeJpeg(url: URL, img: ImageU8, quality: Int = 92, film: FilmInfo? = nil) throws {
        let data = try jpegBytes(img: img, quality: quality, film: film)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public static func toU8(_ pic: Picture16) -> ImageU8 {
        switch pic {
        case .rgb(let im):
            return ImageU8(rows: im.rows, cols: im.cols, channels: 3, data: im.data.map { UInt8($0 >> 8) })
        case .grey(let p):
            return ImageU8(rows: p.rows, cols: p.cols, channels: 1, data: p.data.map { UInt8($0 >> 8) })
        }
    }

    @inline(__always)
    private static func srgbToLinear(_ v: UInt16) -> Float {
        let s = Float(v) / 65535.0
        return s <= 0.04045 ? (s / 12.92) : pow((s + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    private static func linearToSrgb(_ lIn: Float) -> UInt16 {
        let l = min(max(lIn, 0.0), 1.0)
        let s = l <= 0.0031308 ? (12.92 * l) : (1.055 * pow(l, 1.0 / 2.4) - 0.055)
        return UInt16(min(max((s * 65535.0).rounded(), 0.0), 65535.0))
    }

    public static func insetPx(_ n: Int, inset: Float) -> Int {
        let clamped = min(max(inset, 0.0), 0.45)
        return min(Int((Float(n) * clamped).rounded()), max(0, n - 1) / 2)
    }

    public static func autoBlackPointWithin(_ plane: inout PlaneU16, inset: Float = 0.0) {
        let h = plane.rows, w = plane.cols
        guard h > 0, w > 0 else { return }
        let dy = insetPx(h, inset: inset)
        let dx = insetPx(w, inset: inset)
        var hist = [UInt64](repeating: 0, count: 65536)
        var innerCount = 0
        for y in dy..<(h - dy) {
            let off = y * w
            for x in dx..<(w - dx) {
                hist[Int(plane.data[off + x])] += 1
                innerCount += 1
            }
        }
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
        for i in 0..<plane.data.count { plane.data[i] = lut[Int(plane.data[i])] }
    }

    public static func thumbnail(_ img: ImageU8) -> ImageU8 {
        let h = img.rows, w = img.cols, c = img.channels
        let step = max(h / 600, w / 600, 1)
        let ny = stride(from: 0, to: h, by: step).map { $0 }
        let nx = stride(from: 0, to: w, by: step).map { $0 }
        var out = ImageU8(rows: ny.count, cols: nx.count, channels: c)
        for (dy, sy) in ny.enumerated() {
            for (dx, sx) in nx.enumerated() {
                let sOff = (sy * w + sx) * c
                let dOff = (dy * nx.count + dx) * c
                for k in 0..<c { out.data[dOff + k] = img.data[sOff + k] }
            }
        }
        return out
    }

    public static func previewStrip(_ img: ImageU8) -> ImageU8 {
        // np.rot90(k=1): (h, w, c) -> (w, h, c)
        let h = img.rows, w = img.cols, c = img.channels
        var out = ImageU8(rows: w, cols: h, channels: c)
        for y in 0..<h {
            for x in 0..<w {
                let dstY = w - 1 - x
                let dstX = y
                let sOff = (y * w + x) * c
                let dOff = (dstY * h + dstX) * c
                for k in 0..<c { out.data[dOff + k] = img.data[sOff + k] }
            }
        }
        return out
    }

    public static func contactSheet(frames: [(index: Int, url: URL, turnDeg: Int)]) throws -> ImageU8? {
        let colsLimit = 6, longSide = 480, pad = 10, labelH = 26
        let items = frames.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        if items.isEmpty { return nil }

        func quarter(_ turn: Int) -> Bool {
            posMod(turn, 180) == 90
        }

        var sizes: [(Int, Int)] = []
        for item in items {
            guard let src = CGImageSourceCreateWithURL(item.url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let pw = props[kCGImagePropertyPixelWidth] as? Int,
                  let ph = props[kCGImagePropertyPixelHeight] as? Int else {
                throw PakonImageError.message("\(item.url.path): unable to inspect JPEG dimensions")
            }
            sizes.append(quarter(item.turnDeg) ? (ph, pw) : (pw, ph))
        }

        let aspects = sizes.map { Double($0.0) / Double(max($0.1, 1)) }.sorted()
        let medAspect = aspects[aspects.count / 2]
        let (cellW, cellH): (Int, Int) = medAspect >= 1.0
            ? (longSide, max(1, Int((Double(longSide) / medAspect).rounded())))
            : (max(1, Int((Double(longSide) * medAspect).rounded())), longSide)

        let cols = min(colsLimit, items.count)
        let rows = (items.count + cols - 1) / cols
        let sw = cols * cellW + (cols + 1) * pad
        let sh = rows * (cellH + labelH) + (rows + 1) * pad

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: sw,
            height: sh,
            bitsPerComponent: 8,
            bytesPerRow: sw * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw PakonImageError.message("failed to create contact sheet CGContext")
        }

        // Fill #161616
        ctx.setFillColor(red: 22.0 / 255.0, green: 22.0 / 255.0, blue: 22.0 / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: sw, height: sh))

        let font = CTFontCreateWithName("Helvetica" as CFString, 15.0, nil)
        let fgColor = CGColor(colorSpace: colorSpace, components: [226.0 / 255.0, 226.0 / 255.0, 226.0 / 255.0, 1.0])!

        for (k, item) in items.enumerated() {
            guard let src = CGImageSourceCreateWithURL(item.url as CFURL, nil),
                  let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            let r = k / cols, c = k % cols
            let cellX = pad + c * (cellW + pad)
            let cellTopY = pad + r * (cellH + labelH + pad)

            let tw = quarter(item.turnDeg) ? cg.height : cg.width
            let th = quarter(item.turnDeg) ? cg.width : cg.height
            let s = min(Double(cellW) / Double(max(tw, 1)), Double(cellH) / Double(max(th, 1)))
            let fw = min(max(Int((Double(tw) * s).rounded()), 1), cellW)
            let fh = min(max(Int((Double(th) * s).rounded()), 1), cellH)

            let dx = (cellW - fw) / 2
            let dy = (cellH - fh) / 2
            let drawX = cellX + dx
            let drawBottomY = sh - (cellTopY + dy + fh)

            ctx.saveGState()
            let cx = CGFloat(drawX) + CGFloat(fw) * 0.5
            let cy = CGFloat(drawBottomY) + CGFloat(fh) * 0.5
            ctx.translateBy(x: cx, y: cy)
            let normTurn = posMod(item.turnDeg, 360)
            ctx.rotate(by: -CGFloat(normTurn) * (.pi / 180.0))
            let (rw, rh) = quarter(normTurn) ? (CGFloat(fh), CGFloat(fw)) : (CGFloat(fw), CGFloat(fh))
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: -rw * 0.5, y: -rh * 0.5, width: rw, height: rh))
            ctx.restoreGState()

            let label = String(format: "Frame %02d", item.index)
            let attr = NSAttributedString(string: label, attributes: [
                kCTFontAttributeName as NSAttributedString.Key: font,
                kCTForegroundColorAttributeName as NSAttributedString.Key: fgColor,
            ])
            let line = CTLineCreateWithAttributedString(attr)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: CGFloat(cellX + 2), y: CGFloat(sh - (cellTopY + cellH + 19)))
            CTLineDraw(line, ctx)
        }

        guard let rgbaData = ctx.data else {
            throw PakonImageError.message("missing contact sheet pixel buffer")
        }
        let rgbaPtr = rgbaData.bindMemory(to: UInt8.self, capacity: sw * sh * 4)
        var rgbOut = ImageU8(rows: sh, cols: sw, channels: 3)
        for i in 0..<(sw * sh) {
            rgbOut.data[3 * i] = rgbaPtr[4 * i]
            rgbOut.data[3 * i + 1] = rgbaPtr[4 * i + 1]
            rgbOut.data[3 * i + 2] = rgbaPtr[4 * i + 2]
        }
        return rgbOut
    }

    public static func writeContactSheet(url: URL, frames: [(index: Int, url: URL, turnDeg: Int)]) throws -> Bool {
        guard let sheet = try contactSheet(frames: frames) else { return false }
        try writeJpeg(url: url, img: sheet, quality: 90, film: nil)
        return true
    }
}
