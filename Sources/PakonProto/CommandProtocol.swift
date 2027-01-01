import Foundation

/// Typed Pakon wire command pairing outbound request frame construction with reply parsing.
public protocol PakonCommand<Response>: Sendable {
    associatedtype Response: Sendable
    var requestFrame: Frame { get }
    var commandDescription: String { get }
    func parseReply(_ reply: Frame) -> Response?
}

public extension PakonCommand {
    var commandDescription: String { String(describing: Self.self) }
}

/// Mixin for single-register `.read` commands that validate packet type, exact payload length,
/// and responding bus address automatically.
public protocol RegisterReadCommand<Response>: PakonCommand {
    var address: UInt8 { get }
    var register: UInt8 { get }
    var readLength: UInt8 { get }
    func parseRegisterPayload(flags: UInt8, payload: ArraySlice<UInt8>) -> Response?
}

public extension RegisterReadCommand {
    var requestFrame: Frame {
        try! Frame(type: .read, data: [address, readLength, register])
    }

    func parseReply(_ reply: Frame) -> Response? {
        let d = reply.data
        guard reply.rawType == PacketType.read.rawValue,
              d.count == 2 + Int(readLength),
              d[0] == address else {
            return nil
        }
        return parseRegisterPayload(flags: d[1], payload: d[2...])
    }
}

/// Reads the 4 film-path opto-sensor levels (`reg 0x93`, 4 bytes) from the LOW PIC.
public struct SenseReadCommand: RegisterReadCommand {
    public typealias Response = [UInt8]
    public let address: UInt8
    public var register: UInt8 { 0x93 }
    public var readLength: UInt8 { 0x04 }
    public var commandDescription: String { "sensor levels" }

    public init(low: UInt8) {
        self.address = low
    }

    public func parseRegisterPayload(flags: UInt8, payload: ArraySlice<UInt8>) -> [UInt8]? {
        Array(payload)
    }
}

/// Reads pending event status (`reg 0x02`, 1 byte) from a PIC; returns `nil` when bit 7 is unset.
public struct EventReadCommand: RegisterReadCommand {
    public typealias Response = UInt8
    public let address: UInt8
    public var register: UInt8 { 0x02 }
    public var readLength: UInt8 { 0x01 }
    public var commandDescription: String { "event status" }

    public init(address: UInt8) {
        self.address = address
    }

    public func parseRegisterPayload(flags: UInt8, payload: ArraySlice<UInt8>) -> UInt8? {
        guard (flags & 0x80) != 0 else { return nil }
        return payload[payload.startIndex]
    }
}

/// Reads lamp status flags (`reg 0x83`, 1 byte) from the LOW PIC.
public struct LampFlagsCommand: RegisterReadCommand {
    public typealias Response = UInt8
    public let address: UInt8
    public var register: UInt8 { 0x83 }
    public var readLength: UInt8 { 0x01 }
    public var commandDescription: String { "lamp flags" }

    public init(low: UInt8) {
        self.address = low
    }

    public func parseRegisterPayload(flags: UInt8, payload: ArraySlice<UInt8>) -> UInt8? {
        payload[payload.startIndex]
    }
}

/// Reads lamp and board temperatures (`reg 0x88`, 4 bytes = two signed 1/16 °C words) from the LOW PIC.
public struct LampTempsCommand: RegisterReadCommand {
    public typealias Response = (Double, Double)
    public let address: UInt8
    public var register: UInt8 { 0x88 }
    public var readLength: UInt8 { 0x04 }
    public var commandDescription: String { "lamp temperatures" }

    public init(low: UInt8) {
        self.address = low
    }

    public func parseRegisterPayload(flags: UInt8, payload: ArraySlice<UInt8>) -> (Double, Double)? {
        let base = payload.startIndex
        func temp(_ offset: Int) -> Double {
            let lo = UInt16(payload[base + offset])
            let hi = UInt16(payload[base + offset + 1])
            return Double(Int16(bitPattern: lo | (hi << 8))) / 16.0
        }
        return (temp(0), temp(2))
    }
}

/// Polls host bridge status flags (`readStatus` on `AD_HOST`).
public struct HostStatusCommand: PakonCommand {
    public var commandDescription: String { "host poll" }

    public init() {}

    public var requestFrame: Frame {
        try! Frame(type: .readStatus, data: [BusAddress.host.rawValue])
    }

    public func parseReply(_ reply: Frame) -> UInt8? {
        guard reply.rawType == PacketType.readStatus.rawValue,
              reply.count >= 2,
              reply.addr == BusAddress.host.rawValue else {
            return nil
        }
        return reply.data[1]
    }
}

/// Sends a presence probe (`command [addr, 0x00, 0x00]`) and extracts the reply status byte.
public struct PicProbeCommand: PakonCommand {
    public let address: UInt8
    public var commandDescription: String { String(format: "probe 0x%02x", address) }

    public init(address: UInt8) {
        self.address = address
    }

    public var requestFrame: Frame {
        try! Frame(type: .command, data: [address, 0x00, 0x00])
    }

    public func parseReply(_ reply: Frame) -> UInt8? {
        guard reply.rawType == PacketType.response.rawValue,
              reply.count >= 2,
              reply.addr == address else {
            return nil
        }
        return reply.data[1]
    }
}
