import Foundation
import CryptoKit
import PakonProto
import PakonUSB

public struct EepromSections: Equatable, Sendable {
    public var data: [(String, [UInt8])] = []
    public var error: String? = nil
    public var sawNoDevice: Bool = false

    public init(data: [(String, [UInt8])] = [], error: String? = nil, sawNoDevice: Bool = false) {
        self.data = data
        self.error = error
        self.sawNoDevice = sawNoDevice
    }

    public var isComplete: Bool {
        guard error == nil, data.count == EEPROMReader.sections.count else { return false }
        return zip(data, EEPROMReader.sections).allSatisfy { actual, expected in
            actual.0 == expected.0 && actual.1.count == expected.2
        }
    }

    public static func == (lhs: EepromSections, rhs: EepromSections) -> Bool {
        lhs.error == rhs.error &&
        lhs.sawNoDevice == rhs.sawNoDevice &&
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

    private static func isNoDevice(_ error: Error) -> Bool {
        if case ScanError.noDevice = error { return true }
        if case USBError.noDevice = error { return true }
        return false
    }

    private static func readSection(
        _ link: PakonLink,
        offset: UInt16,
        length: Int,
        timeoutMs: UInt32,
        received: inout [UInt8],
        sawNoDevice: inout Bool
    ) -> String? {
        while received.count < length {
            let size = min(received.isEmpty ? 8 : 32, length - received.count)
            let select = ControlXfer(requestType: 0x40, request: 0xA4, value: 0x00A5, index: 0x1234, length: 0, data: [])
            do {
                _ = try link.control(select, timeoutMs: timeoutMs)
            } catch {
                if isNoDevice(error) { sawNoDevice = true }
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
                if isNoDevice(error) { sawNoDevice = true }
                return "EEPROM read: \(error.localizedDescription)"
            }
        }
        return nil
    }

    public static func readSerialAndType(
        _ link: PakonLink,
        timeoutMs: UInt32 = 2000
    ) throws -> (serial: UInt32, scannerType: UInt16)? {
        for index in 0..<2 {
            let (_, offset, length) = sections[index]
            var received = [UInt8]()
            received.reserveCapacity(length)
            var sawNoDevice = false
            let err = readSection(
                link,
                offset: offset,
                length: length,
                timeoutMs: timeoutMs,
                received: &received,
                sawNoDevice: &sawNoDevice
            )
            if sawNoDevice {
                throw ScanError.noDevice
            }
            guard err == nil, received.count == length else { continue }
            var copies: [[UInt8]?] = [nil, nil, nil, nil]
            copies[index] = received
            let decoded = EepromLayout.decode(copies)
            if decoded.selected[0] != nil,
               decoded.scannerType == EepromLayout.typeF135 || decoded.scannerType == EepromLayout.typeF135Plus,
               let st = UInt16(exactly: decoded.scannerType) {
                return (serial: decoded.serial, scannerType: st)
            }
        }
        return nil
    }

    public static func readSections(_ link: PakonLink, timeoutMs: UInt32 = 2000) -> EepromSections {
        var out = EepromSections()
        for (name, offset, length) in sections {
            var received = [UInt8]()
            received.reserveCapacity(length)
            var sawNoDevice = false
            let err = readSection(
                link,
                offset: offset,
                length: length,
                timeoutMs: timeoutMs,
                received: &received,
                sawNoDevice: &sawNoDevice
            )
            out.data.append((name, received))
            if sawNoDevice {
                out.sawNoDevice = true
            }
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

    public static func sha256Hex(fileAt url: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        var hasher = SHA256()
        do {
            while true {
                guard let chunk = try fh.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
