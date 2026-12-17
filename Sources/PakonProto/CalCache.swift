import Foundation

public enum CalAction: String, Equatable, Sendable {
    case reuse
    case refresh
    case full

    public var name: String { rawValue }
}

public struct CalRecord: Equatable, Sendable {
    public var serial: UInt32
    public var offset: UInt32
    public var film: FilmKind
    public var when: Int64
    public var whenFull: Int64
    public var gain: [Int32]   // count 3
    public var off: [Int32]    // count 3
    public var cur: [UInt32]   // count 4
    public var duty: [UInt16]  // count 4
    public var linePx: Int
    public var linesDark: Int
    public var linesBright: Int
    public var dark: [Double]   // 4 * linePx
    public var bright: [Double] // 4 * linePx

    public init(
        serial: UInt32,
        offset: UInt32,
        film: FilmKind,
        when: Int64,
        whenFull: Int64,
        gain: [Int32],
        off: [Int32],
        cur: [UInt32],
        duty: [UInt16],
        linePx: Int,
        linesDark: Int,
        linesBright: Int,
        dark: [Double],
        bright: [Double]
    ) {
        self.serial = serial
        self.offset = offset
        self.film = film
        self.when = when
        self.whenFull = whenFull
        self.gain = gain
        self.off = off
        self.cur = cur
        self.duty = duty
        self.linePx = linePx
        self.linesDark = linesDark
        self.linesBright = linesBright
        self.dark = dark
        self.bright = bright
    }
}

public enum CalCache {
    public static let intervalS: Int64 = 60 * 60
    public static let fullS: Int64 = 72000

    private static let magic: [UInt8] = Array("PKCAL001".utf8)
    private static let bom: UInt32 = 0x0102_0304
    private static let maxLinePx = 16384

    public static func needed(now: Int64, when: Int64, whenFull: Int64) -> CalAction {
        if when <= 0 || whenFull <= 0 || when > now || whenFull > now || now - whenFull > fullS {
            return .full
        } else if now - when > intervalS {
            return .refresh
        } else {
            return .reuse
        }
    }

    public static func path(dir: URL, film: FilmKind, base: UInt32, ir: Bool) -> URL? {
        let basePart: String
        switch base {
        case 16: basePart = ""
        case 4, 8: basePart = "-base\(base)"
        default: return nil
        }
        let noir = ir ? "" : "-noir"
        return dir.appendingPathComponent("calibration-\(film.name)\(basePart)\(noir).bin")
    }

    public static func encode(_ rec: CalRecord) throws -> Data {
        let nt = LightCal.nch * rec.linePx
        guard rec.linePx > 0, rec.dark.count == nt, rec.bright.count == nt,
              rec.gain.count == 3, rec.off.count == 3, rec.cur.count == 4, rec.duty.count == 4 else {
            throw NSError(domain: "CalCache", code: 1, userInfo: [NSLocalizedDescriptionKey: "calibration tables missing or wrong size"])
        }
        var data = Data()
        data.reserveCapacity(120 + 16 * nt)

        func appendLE<T: FixedWidthInteger>(_ val: T) {
            var v = val.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func appendDoubleLE(_ val: Double) {
            appendLE(val.bitPattern)
        }

        data.append(contentsOf: magic)
        appendLE(bom)
        appendLE(Int32(bitPattern: rec.serial))
        appendLE(Int32(bitPattern: rec.offset))
        appendLE(Int32(rec.film.rawValue))
        appendLE(rec.when)
        appendLE(rec.whenFull)
        for c in 0..<3 {
            appendLE(rec.gain[c])
            appendLE(rec.off[c])
        }
        for c in 0..<4 {
            appendLE(Int32(bitPattern: rec.cur[c]))
            appendLE(Int32(rec.duty[c]))
        }
        appendLE(Int64(rec.linePx))
        appendLE(Int64(rec.linesDark))
        appendLE(Int64(rec.linesBright))
        for v in rec.dark { appendDoubleLE(v) }
        for v in rec.bright { appendDoubleLE(v) }
        return data
    }

    public static func save(_ rec: CalRecord, to url: URL) throws {
        let bytes = try encode(rec)
        let tmp = URL(fileURLWithPath: url.path + ".tmp")
        do {
            try bytes.write(to: tmp, options: [])
            let fh = try FileHandle(forWritingTo: tmp)
            try fh.synchronize()
            try fh.close()
            if rename(tmp.path, url.path) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    public static func load(from url: URL, serial: UInt32, offset: UInt32, film: FilmKind, linePx: Int) -> CalRecord? {
        guard let data = try? Data(contentsOf: url), data.count >= 120 else { return nil }
        var pos = 0
        func readBytes(_ n: Int) -> Data? {
            guard pos + n <= data.count else { return nil }
            let sub = data.subdata(in: pos..<(pos + n))
            pos += n
            return sub
        }
        func readU32() -> UInt32? {
            guard let b = readBytes(4) else { return nil }
            return b.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
        }
        func readI32() -> Int32? {
            readU32().map { Int32(bitPattern: $0) }
        }
        func readI64() -> Int64? {
            guard let b = readBytes(8) else { return nil }
            return b.withUnsafeBytes { $0.loadUnaligned(as: Int64.self).littleEndian }
        }
        func readDoubles(_ n: Int) -> [Double]? {
            guard let b = readBytes(8 * n) else { return nil }
            var out = [Double]()
            out.reserveCapacity(n)
            b.withUnsafeBytes { raw in
                for i in 0..<n {
                    let bits = raw.loadUnaligned(fromByteOffset: 8 * i, as: UInt64.self).littleEndian
                    out.append(Double(bitPattern: bits))
                }
            }
            return out
        }

        guard let hdr = readBytes(8), Array(hdr) == magic, readU32() == bom else { return nil }
        guard let rs = readU32(), let ro = readU32(), let rf = readI32(),
              let when = readI64(), let whenFull = readI64() else { return nil }

        var gain = [Int32](repeating: 0, count: 3)
        var off = [Int32](repeating: 0, count: 3)
        for c in 0..<3 {
            guard let g = readI32(), let o = readI32() else { return nil }
            gain[c] = g
            off[c] = o
        }
        var cur = [UInt32](repeating: 0, count: 4)
        var duty = [UInt16](repeating: 0, count: 4)
        for c in 0..<4 {
            guard let cv = readU32(), let dv = readI32() else { return nil }
            cur[c] = cv
            duty[c] = UInt16(truncatingIfNeeded: dv)
        }
        guard let lp64 = readI64(), let ld64 = readI64(), let lb64 = readI64(),
              lp64 > 0, lp64 <= Int64(maxLinePx), ld64 >= 0, lb64 >= 0,
              rf >= 0, let rfilm = FilmKind(rawValue: UInt32(rf)) else { return nil }

        let lp = Int(lp64)
        if rs != serial || ro != offset || rfilm != film || (linePx != 0 && lp != linePx) {
            return nil
        }
        let nt = LightCal.nch * lp
        guard let dark = readDoubles(nt), let bright = readDoubles(nt) else { return nil }
        return CalRecord(
            serial: rs,
            offset: ro,
            film: rfilm,
            when: when,
            whenFull: whenFull,
            gain: gain,
            off: off,
            cur: cur,
            duty: duty,
            linePx: lp,
            linesDark: Int(ld64),
            linesBright: Int(lb64),
            dark: dark,
            bright: bright
        )
    }
}
