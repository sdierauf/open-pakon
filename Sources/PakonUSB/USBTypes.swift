import Foundation

public enum PakonUSBIDs {
    public static let vid: UInt16 = 0x0F05
    public static let warmPid: UInt16 = 0xF135
    public static let coldPid: UInt16 = 0xF235

    public static let epCmdOut: UInt8 = 0x01
    public static let epCmdIn: UInt8 = 0x81
    public static let epImageIn: UInt8 = 0x86

    /// 32 × 20 KiB = 640 KiB (~95 ms headroom at 6.7 MB/s).
    public static let defaultRingDepth = 32
    public static let fx2TimeoutMs: UInt32 = 1000
    public static let drainTimeoutMs: UInt32 = 2000
    public static let forbiddenRequest: UInt8 = 0xA2
}

public enum DevClass: Equatable, Sendable {
    case cold
    case warm
}

public struct DevInfo: Equatable, Hashable, Sendable {
    public var vid: UInt16
    public var pid: UInt16
    public var bus: String
    public var address: UInt8
    public var devClass: UInt8
    public var version: UInt16

    public init(vid: UInt16, pid: UInt16, bus: String, address: UInt8, devClass: UInt8, version: UInt16) {
        self.vid = vid
        self.pid = pid
        self.bus = bus
        self.address = address
        self.devClass = devClass
        self.version = version
    }

    public var isWarm: Bool { vid == PakonUSBIDs.vid && pid == PakonUSBIDs.warmPid }
    public var isCold: Bool { vid == PakonUSBIDs.vid && pid == PakonUSBIDs.coldPid }
}

public enum USBError: Error, LocalizedError, Equatable, Sendable {
    case noDevice
    case timeout
    case cancelled
    case stall
    case refused(String)
    case firmware(String)
    case usb(String)

    public var errorDescription: String? {
        switch self {
        case .noDevice: return "no Pakon scanner found"
        case .timeout: return "USB timeout"
        case .cancelled: return "USB transfer cancelled"
        case .stall: return "endpoint stalled"
        case .refused(let s): return "refused: \(s)"
        case .firmware(let s): return "firmware: \(s)"
        case .usb(let s): return "USB: \(s)"
        }
    }
}

public enum USBPolicy {
    public static func checkRequest(bmRequestType: UInt8, request: UInt8) throws(USBError) {
        let ty = (bmRequestType >> 5) & 3
        if ty == 3 {
            throw USBError.refused(String(format: "reserved request type 0x%02x", bmRequestType))
        }
        if ty == 2 && request == PakonUSBIDs.forbiddenRequest {
            throw USBError.refused(String(format: "vendor request 0x%02x", PakonUSBIDs.forbiddenRequest))
        }
    }

    public static func alignChunkSize(_ chunkSize: Int, maxPacketSize: Int) -> Int {
        let mps = max(maxPacketSize, 1)
        let n = max((chunkSize + mps - 1) / mps, 1)
        return n * mps
    }
}
