import Foundation
import Synchronization
import PakonProto
import PakonUSB

public enum ScanError: Error, LocalizedError, Equatable, Sendable {
    case timeout
    case stall
    case proto(String)
    case status(UInt8)
    case param(String)
    case noDevice
    case usb(String)
    case lamp(UInt8?)

    public var errorDescription: String? {
        switch self {
        case .timeout: return "timeout"
        case .stall: return "endpoint stalled"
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
        case .stall: return .stall
        case .cancelled: return .usb("transfer cancelled")
        case .noDevice: return .noDevice
        case .refused(let s): return .param(s)
        default: return .usb(e.localizedDescription)
        }
    }

    public static func normalize(_ error: any Error) -> ScanError {
        if let se = error as? ScanError { return se }
        if let ue = error as? USBError { return .from(ue) }
        return .usb(error.localizedDescription)
    }

    public static func isNoDevice(_ error: any Error) -> Bool {
        if case ScanError.noDevice = error { return true }
        if case USBError.noDevice = error { return true }
        return false
    }
}

public typealias AtomicFlag = PakonProto.AtomicFlag

public enum ScanLogger {
    private struct State: Sendable {
        var sink: (@Sendable (String) -> Void)?
        var configuredLevel: UInt8?
    }

    private static let state = Mutex(State())

    public static func setSink(_ newSink: (@Sendable (String) -> Void)?) {
        state.withLock { $0.sink = newSink }
    }

    public static func setDebugLevel(_ level: UInt8?) {
        state.withLock { $0.configuredLevel = level }
    }

    public static var debugLevel: UInt8 {
        if let s = ProcessInfo.processInfo.environment["PAKON_DEBUG"], let v = UInt8(s) {
            return v
        }
        return state.withLock { $0.configuredLevel ?? 0 }
    }

    public static func log(_ level: UInt8, _ msg: String) {
        if level == 0 || debugLevel >= level {
            let sink = state.withLock { $0.sink }
            if let sink {
                sink(msg)
            } else {
                fputs("\(msg)\n", stderr)
            }
        }
    }
}

public protocol PakonLink: AnyObject {
    var clock: any ScanClock { get }
    var isReplaying: Bool { get }
    func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int
    func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data
    func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int
    func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data
    func startImageStream(chunk: Int, depth: Int) throws
    func stopImageStream()
    func abortImageStream()
}

public extension PakonLink {
    var clock: any ScanClock { SystemScanClock() }
    var isReplaying: Bool { false }
    func startImageStream(chunk: Int, depth: Int) throws {}
    func stopImageStream() {}
    func abortImageStream() { stopImageStream() }

    /// Sends a typed `PakonCommand` and parses its reply, throwing `ScanError.proto` if the reply
    /// does not conform to the command's expected wire contract.
    func send<C: PakonCommand>(_ command: C, timeoutMs: UInt32) throws(ScanError) -> C.Response {
        let reply = try ScanCommand.cmdReply(self, frame: command.requestFrame, timeoutMs: timeoutMs)
        guard let parsed = command.parseReply(reply) else {
            throw .proto("\(command.commandDescription): reply \(reply)")
        }
        return parsed
    }

    /// Sends a typed `PakonCommand` and returns the parsed reply, or `nil` when the reply does not
    /// carry a payload for this command (propagating transport errors such as `.noDevice`/`.timeout`).
    func trySend<C: PakonCommand>(_ command: C, timeoutMs: UInt32) throws(ScanError) -> C.Response? {
        let reply = try ScanCommand.cmdReply(self, frame: command.requestFrame, timeoutMs: timeoutMs)
        return command.parseReply(reply)
    }
}

/// Stack-allocated noncopyable RAII guard for the async bulk IN image stream.
public struct ImageStreamGuard: ~Copyable {
    public let link: PakonLink
    private var armed = true

    public init(link: PakonLink, chunk: Int, depth: Int) throws(ScanError) {
        self.link = link
        do {
            try link.startImageStream(chunk: chunk, depth: depth)
        } catch {
            throw ScanError.normalize(error)
        }
    }

    public consuming func stop() {
        if armed {
            armed = false
            link.stopImageStream()
        }
    }

    public consuming func disarm() {
        armed = false
    }

    deinit {
        if armed {
            link.stopImageStream()
        }
    }
}

public final class USBDeviceLink: PakonLink, Sendable {
    public let device: USBDevice

    public init(_ device: USBDevice) {
        self.device = device
    }

    public func sendCmd(_ wire: Data, timeoutMs: UInt32) throws(ScanError) -> Int {
        do {
            return try device.sendCmd(wire, timeoutMs: timeoutMs)
        } catch {
            throw ScanError.from(error)
        }
    }

    public func recvCmd(maxLength: Int, timeoutMs: UInt32) throws(ScanError) -> Data {
        do {
            return try device.recvCmd(maxLength: maxLength, timeoutMs: timeoutMs)
        } catch {
            throw ScanError.from(error)
        }
    }

    public func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws(ScanError) -> Int {
        do {
            return try device.recvImage(into: buffer, timeoutMs: timeoutMs)
        } catch {
            throw ScanError.from(error)
        }
    }

    public func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws(ScanError) -> Data {
        do {
            return try device.control(xfer, timeoutMs: timeoutMs)
        } catch {
            throw ScanError.from(error)
        }
    }

    public func startImageStream(chunk: Int, depth: Int) throws(ScanError) {
        do {
            try device.startImageStream(chunkSize: chunk, depth: depth)
        } catch {
            throw ScanError.from(error)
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
