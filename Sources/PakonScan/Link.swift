import Foundation
import PakonProto
import PakonUSB

public enum ScanError: Error, LocalizedError, Equatable, Sendable {
    case timeout
    case proto(String)
    case status(UInt8)
    case param(String)
    case noDevice
    case usb(String)
    case lamp(UInt8?)

    public var errorDescription: String? {
        switch self {
        case .timeout: return "timeout"
        case .proto(let s): return "protocol: \(s)"
        case .status(let s): return String(format: "device status 0x%02x", s)
        case .param(let s): return "refused: \(s)"
        case .noDevice: return "no scanner"
        case .usb(let s): return "USB: \(s)"
        case .lamp(let f):
            if let f = f { return String(format: "lamp fault (flags 0x%02x)", f) }
            return "the lamp did not warm up"
        }
    }

    public static func from(_ e: USBError) -> ScanError {
        switch e {
        case .timeout: return .timeout
        case .noDevice: return .noDevice
        case .refused(let s): return .param(s)
        default: return .usb(e.localizedDescription)
        }
    }
}

public final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool

    public init(_ initial: Bool = false) {
        self._value = initial
    }

    public var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}

public enum ScanLogger {
    private static let lock = NSLock()
    private static var sink: ((String) -> Void)?
    private static var configuredLevel: UInt8?

    public static func setSink(_ newSink: ((String) -> Void)?) {
        lock.lock()
        sink = newSink
        lock.unlock()
    }

    public static func setDebugLevel(_ level: UInt8?) {
        lock.lock()
        configuredLevel = level
        lock.unlock()
    }

    public static var debugLevel: UInt8 {
        if let s = ProcessInfo.processInfo.environment["PAKON_DEBUG"], let v = UInt8(s) {
            return v
        }
        lock.lock()
        let v = configuredLevel ?? 0
        lock.unlock()
        return v
    }

    public static func log(_ level: UInt8, _ msg: String) {
        if level == 0 || debugLevel >= level {
            lock.lock()
            let s = sink
            lock.unlock()
            if let s {
                s(msg)
            } else {
                fputs("\(msg)\n", stderr)
            }
        }
    }
}

public protocol PakonLink: AnyObject {
    func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int
    func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data
    func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int
    func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data
    func startImageStream(chunk: Int, depth: Int) throws
    func stopImageStream()
}

public extension PakonLink {
    func startImageStream(chunk: Int, depth: Int) throws {}
    func stopImageStream() {}
}

public final class ImageStreamGuard {
    public let link: PakonLink
    private var armed = true

    public init(link: PakonLink, chunk: Int, depth: Int) throws {
        self.link = link
        try link.startImageStream(chunk: chunk, depth: depth)
    }

    public func stop() {
        if armed {
            armed = false
            link.stopImageStream()
        }
    }

    deinit {
        stop()
    }
}

public final class USBDeviceLink: PakonLink {
    public let device: USBDevice

    public init(_ device: USBDevice) {
        self.device = device
    }

    public func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
        do {
            return try device.sendCmd(wire, timeoutMs: timeoutMs)
        } catch let e as USBError {
            throw ScanError.from(e)
        }
    }

    public func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
        do {
            return try device.recvCmd(maxLength: maxLength, timeoutMs: timeoutMs)
        } catch let e as USBError {
            throw ScanError.from(e)
        }
    }

    public func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int {
        do {
            return try device.recvImage(into: buffer, timeoutMs: timeoutMs)
        } catch let e as USBError {
            throw ScanError.from(e)
        }
    }

    public func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data {
        do {
            return try device.control(xfer, timeoutMs: timeoutMs)
        } catch let e as USBError {
            throw ScanError.from(e)
        }
    }

    public func startImageStream(chunk: Int, depth: Int) throws {
        do {
            try device.startImageStream(chunkSize: chunk, depth: depth)
        } catch let e as USBError {
            throw ScanError.from(e)
        }
    }

    public func stopImageStream() {
        device.stopImageStream()
    }
}

public extension USBDevice {
    func link() -> USBDeviceLink {
        USBDeviceLink(self)
    }
}
