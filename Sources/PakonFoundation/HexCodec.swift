import Foundation

/// Shared strict hex decoding/encoding helpers used by protocol, firmware, script, and trace modules.
public enum HexCodec {
    public static func parseByte(_ high: UInt8, _ low: UInt8) -> UInt8? {
        guard let hi = nibble(high), let lo = nibble(low) else { return nil }
        return (hi << 4) | lo
    }

    public static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    public static func decode(_ hex: String) -> [UInt8]? {
        let clean = hex.utf8.filter { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }
        guard clean.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(clean.count / 2)
        var i = 0
        while i < clean.count {
            guard let b = parseByte(clean[i], clean[i + 1]) else { return nil }
            out.append(b)
            i += 2
        }
        return out
    }

    public static func encode(_ bytes: [UInt8], separator: String = "") -> String {
        bytes.map { String(format: "%02x", $0) }.joined(separator: separator)
    }
}
