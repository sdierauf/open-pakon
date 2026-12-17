import Foundation

public struct HexRecord: Equatable, Sendable {
    public var addr: UInt16
    public var ty: UInt8
    public var data: [UInt8]
}

public struct HexChunk: Equatable, Sendable {
    public var addr: UInt32
    public var data: [UInt8]
}

public indirect enum HexError: Error, LocalizedError, Equatable, Sendable {
    case noColon
    case badHeader
    case truncated(Int)
    case missingChecksum
    case checksum(UInt8)
    case trailingJunk
    case badAddressRecord
    case unsupportedType(UInt8)
    case noEof
    case line(Int, HexError)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .noColon: return "line does not start with ':'"
        case .badHeader: return "truncated/invalid header"
        case .truncated(let i): return "truncated data (byte \(i))"
        case .missingChecksum: return "missing checksum"
        case .checksum(let c): return String(format: "checksum mismatch (got %02x)", c)
        case .trailingJunk: return "trailing junk after record"
        case .badAddressRecord: return "address record length != 2"
        case .unsupportedType(let t): return String(format: "unsupported record type %02x", t)
        case .noEof: return "no EOF record"
        case .line(let n, let e): return "hex line \(n): \(e.localizedDescription)"
        case .io(let e): return "hex: \(e)"
        }
    }
}

public enum IntelHex {
    public static let dataType: UInt8 = 0x00
    public static let eofType: UInt8 = 0x01
    public static let esaType: UInt8 = 0x02
    public static let elaType: UInt8 = 0x04

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }

    public static func parseLine(_ line: Substring) throws -> HexRecord {
        let trimmed = line.drop(while: { $0.isWhitespace })
        guard trimmed.first == ":" else { throw HexError.noColon }
        let s = Array(trimmed.dropFirst().utf8)
        var pos = 0
        func next() -> UInt8? {
            guard pos + 1 < s.count, let hi = nibble(s[pos]), let lo = nibble(s[pos + 1]) else { return nil }
            pos += 2
            return (hi << 4) | lo
        }
        guard let count = next(), let ah = next(), let al = next(), let ty = next() else {
            throw HexError.badHeader
        }
        var sum = UInt32(count) + UInt32(ah) + UInt32(al) + UInt32(ty)
        var data = [UInt8]()
        data.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            guard let b = next() else { throw HexError.truncated(i) }
            sum += UInt32(b)
            data.append(b)
        }
        guard let ck = next() else { throw HexError.missingChecksum }
        guard ((sum + UInt32(ck)) & 0xFF) == 0 else { throw HexError.checksum(ck) }
        for c in s[pos...] {
            if c != 0x20 && c != 0x09 && c != 0x0D && c != 0x0A {
                throw HexError.trailingJunk
            }
        }
        return HexRecord(addr: (UInt16(ah) << 8) | UInt16(al), ty: ty, data: data)
    }

    public static func parse(_ text: String) throws -> [HexChunk] {
        var base: UInt32 = 0
        var out = [HexChunk]()
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for (i, line) in lines.enumerated() {
            if line.allSatisfy({ $0.isWhitespace }) { continue }
            let rec: HexRecord
            do {
                rec = try parseLine(line)
            } catch let e as HexError {
                throw HexError.line(i + 1, e)
            }
            func addrWord() throws -> UInt32 {
                guard rec.data.count == 2 else {
                    throw HexError.line(i + 1, .badAddressRecord)
                }
                return UInt32((UInt16(rec.data[0]) << 8) | UInt16(rec.data[1]))
            }
            switch rec.ty {
            case dataType:
                out.append(HexChunk(addr: base &+ UInt32(rec.addr), data: rec.data))
            case eofType:
                return out
            case esaType:
                base = try addrWord() << 4
            case elaType:
                base = try addrWord() << 16
            default:
                throw HexError.line(i + 1, .unsupportedType(rec.ty))
            }
        }
        throw HexError.noEof
    }

    public static func parseFile(_ url: URL) throws -> [HexChunk] {
        let bytes: Data
        do {
            bytes = try Data(contentsOf: url)
        } catch {
            throw HexError.io("cannot open '\(url.path)': \(error.localizedDescription)")
        }
        return try parse(String(decoding: bytes, as: UTF8.self))
    }
}
