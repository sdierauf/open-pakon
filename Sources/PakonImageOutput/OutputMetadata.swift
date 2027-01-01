import Foundation
import CoreGraphics
import PakonImageCore

package typealias TiffTag = (tag: UInt16, type: UInt16, count: UInt32, value: Data)

public struct ContactSheetHeader: Equatable, Sendable {
    public var orderName: String
    public var filmLine: String
    public var frameCount: Int
    public var dateString: String

    public init(orderName: String, filmLine: String, frameCount: Int, dateString: String) {
        self.orderName = orderName
        self.filmLine = filmLine
        self.frameCount = frameCount
        self.dateString = dateString
    }
}

package enum Output {
    @inline(__always)
    package static func ifdLen(_ n: Int) -> Int {
        2 + 12 * n + 4
    }

    package static func ifdEntries(_ tags: [TiffTag], dataAt: Int) -> ([[UInt8]], Data) {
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

    package static func pushIfd(_ out: inout Data, entries: [[UInt8]]) {
        let cntLE = UInt16(entries.count).littleEndian
        withUnsafeBytes(of: cntLE) { out.append(contentsOf: $0) }
        for e in entries { out.append(contentsOf: e) }
        out.append(contentsOf: [0, 0, 0, 0])
    }

    static func s15Fixed16(_ v: Double) -> Int32 {
        Int32((v * 65536.0).rounded())
    }

    static func iccXyzTag(_ xyz: [Int32]) -> Data {
        var b = Data("XYZ \0\0\0\0".utf8)
        for v in xyz {
            let be = v.bigEndian
            withUnsafeBytes(of: be) { b.append(contentsOf: $0) }
        }
        return b
    }

    static func iccDescTag(_ ascii: String) -> Data {
        let asciiData = Data((ascii + "\0").utf8)
        var b = Data("desc\0\0\0\0".utf8)
        let lenBE = UInt32(asciiData.count).bigEndian
        withUnsafeBytes(of: lenBE) { b.append(contentsOf: $0) }
        b.append(asciiData)
        b.append(Data(repeating: 0, count: 8 + 2 + 1 + 67))
        return b
    }

    static func iccTextTag(_ ascii: String) -> Data {
        var b = Data("text\0\0\0\0".utf8)
        b.append(contentsOf: (ascii + "\0").utf8)
        return b
    }

    static func iccSrgbCurvTag() -> Data {
        let n = 1024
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

    static func iccRommCurvTag() -> Data {
        let n = 1024
        var b = Data("curv\0\0\0\0".utf8)
        let nBE = UInt32(n).bigEndian
        withUnsafeBytes(of: nBE) { b.append(contentsOf: $0) }
        // ISO 22028-2 ROMM RGB decoding TRC: inverse of linearToProphoto
        // (16 * L for L < 1/512, else L^(1/1.8)) -> meet point at s = 16/512 = 0.03125
        let toeThreshold = 16.0 / 512.0
        for i in 0..<n {
            let s = Double(i) / Double(n - 1)
            let lin = s < toeThreshold ? s / 16.0 : pow(s, 1.8)
            let v = UInt16(min(max((lin * 65535.0).rounded(), 0.0), 65535.0)).bigEndian
            withUnsafeBytes(of: v) { b.append(contentsOf: $0) }
        }
        return b
    }

    static func iccGammaCurvTag(_ gamma: Double) -> Data {
        var b = Data("curv\0\0\0\0".utf8)
        let oneBE = UInt32(1).bigEndian
        let gU8F8 = UInt16(min(max((gamma * 256.0).rounded(), 0.0), 65535.0)).bigEndian
        withUnsafeBytes(of: oneBE) { b.append(contentsOf: $0) }
        withUnsafeBytes(of: gU8F8) { b.append(contentsOf: $0) }
        return b
    }

    static func assembleIccProfile(desc: String, wtpt: [Int32], r: [Int32], g: [Int32], b: [Int32], trc: Data) -> Data {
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

    static func assembleGrayIccProfile(desc: String, wtpt: [Int32], trc: Data) -> Data {
        let descTag = iccDescTag(desc)
        let cprtTag = iccTextTag("Public Domain")
        let wtptTag = iccXyzTag(wtpt)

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
        out.append(contentsOf: "mntrGRAYXYZ ".utf8)
        for v: UInt16 in [2026, 1, 1, 0, 0, 0] { appendBE16(v) }
        out.append(contentsOf: "acsp".utf8)
        out.append(Data(repeating: 0, count: 4 + 4 + 4 + 4 + 8 + 4))
        appendBE32(0x0000_F6D6)
        appendBE32(0x0001_0000)
        appendBE32(0x0000_D32D)
        out.append(Data(repeating: 0, count: 4 + 16 + 28))

        let tagCount = 4
        let dataStart = 128 + 4 + tagCount * 12
        var body = Data()
        var entries: [(String, UInt32, UInt32)] = []
        func pushData(_ payload: Data) -> (UInt32, UInt32) {
            let off = UInt32(dataStart + body.count)
            body.append(payload)
            while body.count % 4 != 0 { body.append(0) }
            return (off, UInt32(payload.count))
        }
        for (sig, payload) in [("desc", descTag), ("cprt", cprtTag), ("wtpt", wtptTag), ("kTRC", trc)] {
            let (o, s) = pushData(payload)
            entries.append((sig, o, s))
        }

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

    package static let srgbIccProfile: Data = assembleIccProfile(
        desc: "sRGB IEC61966-2.1",
        wtpt: [0x0000_F351, 0x0001_0000, 0x0001_16CC],
        r: [0.43607, 0.22250, 0.01393].map(s15Fixed16),
        g: [0.38515, 0.71688, 0.09710].map(s15Fixed16),
        b: [0.14308, 0.06062, 0.71417].map(s15Fixed16),
        trc: iccSrgbCurvTag()
    )

    package static let prophotoIccProfile: Data = assembleIccProfile(
        desc: "ProPhoto RGB (ROMM)",
        wtpt: [0x0000_F6D6, 0x0001_0000, 0x0000_D32D],
        r: [0.79767, 0.28804, 0.00000].map(s15Fixed16),
        g: [0.13519, 0.71188, 0.00000].map(s15Fixed16),
        b: [0.03134, 0.00009, 0.82491].map(s15Fixed16),
        trc: iccRommCurvTag()
    )

    package static let grayGamma22IccProfile: Data = assembleGrayIccProfile(
        desc: "Gray Gamma 2.2",
        wtpt: [0x0000_F6D6, 0x0001_0000, 0x0000_D32D],
        trc: iccGammaCurvTag(2.2)
    )

    static func shortLE(_ v: UInt16) -> Data {
        var x = v.littleEndian
        return Data(bytes: &x, count: 2)
    }

    static func shortsLE(_ vs: [UInt16]) -> Data {
        var d = Data(capacity: vs.count * 2)
        for v in vs { d.append(shortLE(v)) }
        return d
    }

    static func longLE(_ v: UInt32) -> Data {
        var x = v.littleEndian
        return Data(bytes: &x, count: 4)
    }

    static func longsLE(_ vs: [UInt32]) -> Data {
        var d = Data(capacity: vs.count * 4)
        for v in vs { d.append(longLE(v)) }
        return d
    }

    static func rationalLE(_ num: UInt32, _ den: UInt32) -> Data {
        var d = Data(capacity: 8)
        d.append(longLE(num))
        d.append(longLE(den))
        return d
    }

    static func asciiZ(_ s: String) -> Data {
        var d = Data(capacity: s.utf8.count + 1)
        for byte in s.utf8 where byte != 0 && byte < 0x80 {
            d.append(byte)
        }
        d.append(0)
        return d
    }

    static func assembleTiffHeader(tags initialTags: [TiffTag], exifTags: [TiffTag]) -> Data {
        var tags = initialTags
        if !exifTags.isEmpty {
            tags.append((34665, 4, 1, longLE(0)))
        }
        tags.sort { $0.tag < $1.tag }

        let ifdAt = 8
        let ifd0End = ifdAt + ifdLen(tags.count)
        var (entries, extra) = ifdEntries(tags, dataAt: ifd0End)

        var exifBlock = Data()
        if !exifTags.isEmpty {
            let exifAt = ifd0End + extra.count
            if let k = tags.firstIndex(where: { $0.tag == 34665 }) {
                let eLE = longLE(UInt32(exifAt))
                for i in 0..<4 { entries[k][8 + i] = eLE[i] }
            }
            let exifDataAt = exifAt + ifdLen(exifTags.count)
            let (exifEntries, exifExtra) = ifdEntries(exifTags, dataAt: exifDataAt)
            pushIfd(&exifBlock, entries: exifEntries)
            exifBlock.append(exifExtra)
        }

        let stripAt = UInt32(ifd0End + extra.count + exifBlock.count)
        if let k = tags.firstIndex(where: { $0.tag == 273 }) {
            let sLE = longLE(stripAt)
            for i in 0..<4 { entries[k][8 + i] = sLE[i] }
        }

        var out = Data([0x49, 0x49, 0x2A, 0x00])
        out.append(longLE(UInt32(ifdAt)))
        pushIfd(&out, entries: entries)
        out.append(extra)
        out.append(exifBlock)
        return out
    }


}
