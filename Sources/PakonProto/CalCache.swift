import Foundation
import PakonFoundation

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

    public static func path(dir: URL, film: FilmKind, base: ScanBase, ir: Bool) -> URL {
        let noir = ir ? "" : "-noir"
        return dir.appendingPathComponent("calibration-\(film.name)\(base.cacheSuffix)\(noir).bin")
    }

    public static func path(dir: URL, film: FilmKind, base: UInt32, ir: Bool) -> URL? {
        ScanBase(rawValue: base).map { path(dir: dir, film: film, base: $0, ir: ir) }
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
        try AtomicFileWriter.write(bytes, to: url, createParentDirectory: true, sync: true)
    }

    public static func load(from url: URL, serial: UInt32, offset: UInt32, film: FilmKind, linePx: Int) -> CalRecord? {
        guard let data = try? Data(contentsOf: url), data.count >= 120 else { return nil }
        return BinarySpanReader.withBytes(data) { reader -> CalRecord? in
            guard reader.consumeExact(magic), reader.readLE(UInt32.self) == bom else { return nil }
            guard let rs = reader.readLE(UInt32.self),
                  let ro = reader.readLE(UInt32.self),
                  let rf = reader.readLE(Int32.self),
                  let when = reader.readLE(Int64.self),
                  let whenFull = reader.readLE(Int64.self) else { return nil }

            var gain = [Int32](repeating: 0, count: 3)
            var off = [Int32](repeating: 0, count: 3)
            for c in 0..<3 {
                guard let g = reader.readLE(Int32.self), let o = reader.readLE(Int32.self),
                      g >= 0, g <= 0x3E, o >= -255, o <= 255 else { return nil }
                gain[c] = g
                off[c] = o
            }
            var cur = [UInt32](repeating: 0, count: 4)
            var duty = [UInt16](repeating: 0, count: 4)
            for c in 0..<4 {
                guard let cv = reader.readLE(UInt32.self), let dv = reader.readLE(Int32.self),
                      cv <= 255, dv >= 0, dv <= Int32(UInt16.max) else { return nil }
                cur[c] = cv
                duty[c] = UInt16(dv)
            }
            guard let lp64 = reader.readLE(Int64.self),
                  let ld64 = reader.readLE(Int64.self),
                  let lb64 = reader.readLE(Int64.self),
                  lp64 > 0, lp64 <= Int64(maxLinePx), ld64 > 0, lb64 > 0,
                  rf >= 0, let rfilm = FilmKind(rawValue: UInt32(rf)) else { return nil }

            let lp = Int(lp64)
            if rs != serial || ro != offset || rfilm != film || (linePx != 0 && lp != linePx) {
                return nil
            }
            let nt = LightCal.nch * lp
            guard let dark = reader.readDoublesLE(count: nt),
                  let bright = reader.readDoublesLE(count: nt),
                  reader.isAtEnd else { return nil }
            guard dark.allSatisfy(\.isFinite), bright.allSatisfy(\.isFinite) else { return nil }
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
}
