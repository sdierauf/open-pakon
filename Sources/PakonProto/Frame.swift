import Foundation

public let pakonPacketSize = 36
public let pakonDataMax = 34
public let pakonLeadRows = 200

/// Packet type, byte 0. Type `0` is deliberately absent so it cannot be built.
public enum PacketType: UInt8, CaseIterable, Sendable {
    case read = 1
    case write = 2
    case readStatus = 3
    case command = 4
    case response = 7

    public var isHostOutbound: Bool {
        switch self {
        case .read, .write, .readStatus, .command:
            return true
        case .response:
            return false
        }
    }
}

/// Bus address byte (`data[0]`).
public enum BusAddress: UInt8, CaseIterable, Sendable {
    case host = 0x10
    case picL = 0x20
    case bootPicL = 0x22
    case picM = 0x24
    case bootPicM = 0x26
    case picLPlus = 0x40
    case bootPicLPlus = 0x42
    case picMPlus = 0x44
    case bootPicMPlus = 0x46

    public var isOperational: Bool {
        switch self {
        case .host, .picL, .picM, .picLPlus, .picMPlus:
            return true
        case .bootPicL, .bootPicM, .bootPicLPlus, .bootPicMPlus:
            return false
        }
    }

    public var isBootloader: Bool {
        switch self {
        case .bootPicL, .bootPicM, .bootPicLPlus, .bootPicMPlus:
            return true
        default:
            return false
        }
    }

    public var name: String {
        switch self {
        case .host: return "AD_HOST"
        case .picL: return "AD_PICL"
        case .bootPicL: return "AD_BOOT_PICL"
        case .picM: return "AD_PICM"
        case .bootPicM: return "AD_BOOT_PICM"
        case .picLPlus: return "AD_PICL_PLUS"
        case .bootPicLPlus: return "AD_BOOT_PICL_PLUS"
        case .picMPlus: return "AD_PICM_PLUS"
        case .bootPicMPlus: return "AD_BOOT_PICM_PLUS"
        }
    }
}

/// Reply status, `data[1]` of a device-to-host frame.
public enum ReplyStatus: Equatable, Hashable, Sendable {
    case success
    case notAcked
    case invalidPacket
    case badChecksum
    case usb(UInt8)
    case hostAlgorithm
    case success8
    case busError
    case unknown(UInt8)
    case none

    public init(wireByte b: UInt8) {
        switch b {
        case 0: self = .success
        case 1: self = .notAcked
        case 2: self = .invalidPacket
        case 3: self = .badChecksum
        case 4...6: self = .usb(b)
        case 7: self = .hostAlgorithm
        case 8: self = .success8
        case 9: self = .busError
        default: self = .unknown(b)
        }
    }

    public var name: String {
        switch self {
        case .success: return "success"
        case .notAcked: return "not acked"
        case .invalidPacket: return "invalid packet"
        case .badChecksum: return "bad checksum"
        case .usb(4): return "usb error (4)"
        case .usb(5): return "usb error (5)"
        case .usb(6): return "usb error (6)"
        case .usb, .unknown: return "unknown status"
        case .hostAlgorithm: return "host algorithm error"
        case .success8: return "success (8)"
        case .busError: return "bus error"
        case .none: return "no status (reply too short)"
        }
    }
}

public enum FrameError: Error, LocalizedError, Equatable, Sendable {
    case tooLong(Int)
    case truncated(Int)
    case lengthMismatch(count: UInt8, len: Int)

    public var errorDescription: String? {
        switch self {
        case .tooLong(let n): return "frame data too long: \(n) > \(pakonDataMax)"
        case .truncated(let n): return "frame truncated: \(n) bytes"
        case .lengthMismatch(let count, let len): return "frame length \(len) != 2 + count \(count)"
        }
    }
}

/// Wire frame `[type][count][data; count]`.
public struct Frame: Equatable, Hashable, Sendable, CustomDebugStringConvertible {
    public let rawType: UInt8
    public let data: [UInt8]

    public var packetType: PacketType? { PacketType(rawValue: rawType) }
    public var count: UInt8 { UInt8(data.count) }
    public var wireLength: Int { 2 + data.count }
    public var addr: UInt8 { data.first ?? 0 }

    public var status: ReplyStatus {
        data.count >= 2 ? ReplyStatus(wireByte: data[1]) : .none
    }

    public init(type: PacketType, data: [UInt8]) throws(FrameError) {
        try self.init(rawType: type.rawValue, data: data)
    }

    private init(rawType: UInt8, data: [UInt8]) throws(FrameError) {
        if data.count > pakonDataMax {
            throw FrameError.tooLong(data.count)
        }
        self.rawType = rawType
        self.data = data
    }

    public static func parse(_ raw: [UInt8]) throws(FrameError) -> Frame {
        if raw.count < 2 {
            throw FrameError.truncated(raw.count)
        }
        let count = raw[1]
        if Int(count) > pakonDataMax || raw.count != 2 + Int(count) {
            throw FrameError.lengthMismatch(count: count, len: raw.count)
        }
        return try Frame(rawType: raw[0], data: Array(raw[2...]))
    }

    public static func parse(_ raw: Data) throws(FrameError) -> Frame {
        try parse([UInt8](raw))
    }

    public func toBytes() -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(wireLength)
        out.append(rawType)
        out.append(count)
        out.append(contentsOf: data)
        return out
    }

    public func toData() -> Data {
        Data(toBytes())
    }

    public func isSafeOutbound(allowBootloaderProbe: Bool) -> Bool {
        guard count > 0, packetType?.isHostOutbound == true else { return false }
        guard let busAddr = BusAddress(rawValue: addr) else { return false }
        if busAddr.isOperational {
            return true
        }
        return allowBootloaderProbe
            && busAddr.isBootloader
            && rawType == PacketType.command.rawValue
            && data == [addr, 0x00, 0x00]
    }

    public var debugDescription: String {
        let hex = toBytes().map { String(format: "%02x", $0) }.joined(separator: " ")
        return "Frame[\(hex)]"
    }
}
