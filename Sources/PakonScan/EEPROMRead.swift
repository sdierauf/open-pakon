import Foundation
import CryptoKit
import PakonProto

public struct EepromSections: Equatable, Sendable {
    public var data: [(String, [UInt8])] = []
    public var error: String? = nil

    public init(data: [(String, [UInt8])] = [], error: String? = nil) {
        self.data = data
        self.error = error
    }

    public static func == (lhs: EepromSections, rhs: EepromSections) -> Bool {
        lhs.error == rhs.error &&
        lhs.data.count == rhs.data.count &&
        zip(lhs.data, rhs.data).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
    }
}

public enum EEPROMReader {
    public static let sections: [(String, UInt16, Int)] = [
        ("sectionA_primary", 0x000, EepromLayout.aLen),
        ("sectionA_backup", 0x400, EepromLayout.aLen),
        ("sectionB_primary", 0x800, EepromLayout.bLen),
        ("sectionB_backup", 0xA00, EepromLayout.bLen),
    ]

    public static func filename(for name: String) -> String {
        "eeprom_0x52_\(name).bin"
    }

    private static func readSection(
        _ link: PakonLink,
        offset: UInt16,
        length: Int,
        timeoutMs: UInt32,
        received: inout [UInt8]
    ) -> String? {
        while received.count < length {
            let size = min(received.isEmpty ? 8 : 32, length - received.count)
            let select = ControlXfer(requestType: 0x40, request: 0xA4, value: 0x00A5, index: 0x1234, length: 0, data: [])
            do {
                _ = try link.control(select, timeoutMs: timeoutMs)
            } catch {
                return "EEPROM select: \(error.localizedDescription)"
            }
            let read = ControlXfer(
                requestType: 0xC0,
                request: 0xA9,
                value: offset &+ UInt16(received.count),
                index: 0x1234,
                length: UInt16(size),
                data: []
            )
            do {
                let d = try link.control(read, timeoutMs: timeoutMs)
                received.append(contentsOf: d)
                if d.count != size {
                    return "short/oversized EEPROM read: expected \(size), got \(d.count)"
                }
            } catch {
                return "EEPROM read: \(error.localizedDescription)"
            }
        }
        return nil
    }

    public static func readSections(_ link: PakonLink, timeoutMs: UInt32 = 2000) -> EepromSections {
        var out = EepromSections()
        for (name, offset, length) in sections {
            var received = [UInt8]()
            received.reserveCapacity(length)
            let err = readSection(link, offset: offset, length: length, timeoutMs: timeoutMs, received: &received)
            out.data.append((name, received))
            if let err = err {
                out.error = "\(name): \(err)"
                break
            }
        }
        return out
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
