import Foundation

/// Unified ASCII hexadecimal codec used across Intel HEX, `.pakfw`, `.pakscan`,
/// and USB trace recording/replay.
public enum HexCodec {
    private static let lowerDigits: [UInt8] = Array("0123456789abcdef".utf8)

    @inline(__always)
    public static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            return byte - UInt8(ascii: "0")
        case UInt8(ascii: "A")...UInt8(ascii: "F"):
            return byte - UInt8(ascii: "A") + 10
        case UInt8(ascii: "a")...UInt8(ascii: "f"):
            return byte - UInt8(ascii: "a") + 10
        default:
            return nil
        }
    }

    @inline(__always)
    public static func isAllHex<S: StringProtocol>(_ string: S) -> Bool {
        !string.isEmpty && string.utf8.allSatisfy { nibble($0) != nil }
    }

    /// Strictly decodes an even-length hexadecimal string into bytes.
    /// Returns an empty array for an empty string, or `nil` on odd length or invalid digits.
    public static func decode<S: StringProtocol>(_ hex: S) -> [UInt8]? {
        let utf8 = Array(hex.utf8)
        guard utf8.count % 2 == 0 else { return nil }
        if utf8.isEmpty { return [] }
        let byteCount = utf8.count / 2
        var out = [UInt8](repeating: 0, count: byteCount)
        for i in 0..<byteCount {
            guard let hi = nibble(utf8[2 * i]), let lo = nibble(utf8[2 * i + 1]) else {
                return nil
            }
            out[i] = (hi << 4) | lo
        }
        return out
    }

    /// Strictly decodes an even-length hexadecimal string into `Data`.
    public static func decodeData<S: StringProtocol>(_ hex: S) -> Data? {
        decode(hex).map(Data.init)
    }

    /// Decodes leading hexadecimal byte pairs until the first non-hex character or end of input.
    public static func decodePrefix<S: StringProtocol>(_ string: S) -> [UInt8] {
        let utf8 = Array(string.utf8)
        var out = [UInt8]()
        out.reserveCapacity(utf8.count / 2)
        var i = 0
        while i + 1 < utf8.count {
            guard let hi = nibble(utf8[i]), let lo = nibble(utf8[i + 1]) else { break }
            out.append((hi << 4) | lo)
            i += 2
        }
        return out
    }

    /// Decodes all complete hexadecimal byte pairs in `string`, returning `nil` if any pair
    /// contains a non-hex digit (ignoring a trailing unpaired nibble if present).
    public static func decodePairs<S: StringProtocol>(_ string: S) -> [UInt8]? {
        let utf8 = Array(string.utf8)
        let pairCount = utf8.count / 2
        var out = [UInt8]()
        out.reserveCapacity(pairCount)
        var i = 0
        while i + 1 < utf8.count {
            guard let hi = nibble(utf8[i]), let lo = nibble(utf8[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
            i += 2
        }
        return out
    }

    /// Encodes a raw buffer of bytes as lowercase hexadecimal text.
    public static func encode(_ buffer: UnsafeRawBufferPointer) -> String {
        if buffer.isEmpty { return "" }
        var out = [UInt8](repeating: 0, count: buffer.count * 2)
        for i in 0..<buffer.count {
            let b = buffer[i]
            out[2 * i] = lowerDigits[Int(b >> 4)]
            out[2 * i + 1] = lowerDigits[Int(b & 0x0F)]
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Encodes an array of bytes as lowercase hexadecimal text.
    public static func encode(_ bytes: [UInt8]) -> String {
        if bytes.isEmpty { return "" }
        return bytes.withUnsafeBytes { encode($0) }
    }

    /// Encodes `Data` as lowercase hexadecimal text.
    public static func encode(_ data: Data) -> String {
        if data.isEmpty { return "" }
        return data.withUnsafeBytes { encode($0) }
    }
}
