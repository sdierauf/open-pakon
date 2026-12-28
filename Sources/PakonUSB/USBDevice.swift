import Foundation
import CPakonIOKit
import PakonProto

private final class IOKitAsyncPipe: AsyncBulkPipe {
    private let handle: OpaquePointer
    private let ep: UInt8
    let maxPacketSize: Int

    init(handle: OpaquePointer, ep: UInt8, maxPacketSize: Int) {
        pakon_usb_retain(handle)
        self.handle = handle
        self.ep = ep
        self.maxPacketSize = maxPacketSize
    }

    deinit {
        pakon_usb_release(handle)
    }

    func startAsync() throws {
        var errBuf = [CChar](repeating: 0, count: 256)
        let st = pakon_usb_async_start(handle, &errBuf, errBuf.count)
        if st != PAKON_USB_OK {
            throw USBDevice.mapStatus(st, errBuf: errBuf)
        }
    }

    func stopAsync() {
        pakon_usb_async_stop(handle)
    }

    func submitRead(
        bufferIndex: Int,
        pointer: UnsafeMutablePointer<UInt8>,
        length: Int,
        timeoutMs: UInt32,
        onComplete: @escaping (AsyncReadCompletion) -> Void
    ) -> USBError? {
        final class CallbackBox {
            let idx: Int
            let cb: (AsyncReadCompletion) -> Void
            init(idx: Int, cb: @escaping (AsyncReadCompletion) -> Void) {
                self.idx = idx
                self.cb = cb
            }
        }
        let box = Unmanaged.passRetained(CallbackBox(idx: bufferIndex, cb: onComplete)).toOpaque()
        let st = pakon_usb_async_read(handle, ep, pointer, UInt32(length), timeoutMs, { _, statusRaw, actualLen, bufCtx in
            guard let bufCtx = bufCtx else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(bufCtx).takeRetainedValue()
            let st = pakon_usb_status_t(rawValue: statusRaw)
            let err: USBError?
            switch st {
            case PAKON_USB_OK: err = nil
            case PAKON_USB_TIMEOUT: err = .timeout
            case PAKON_USB_STALL: err = .stall
            case PAKON_USB_NO_DEVICE, PAKON_USB_DISCONNECTED: err = .noDevice
            case PAKON_USB_CANCELLED: err = .cancelled
            case PAKON_USB_REFUSED: err = .refused("refused")
            default: err = .usb("async read error \(statusRaw)")
            }
            let partialCancel = (st == PAKON_USB_CANCELLED && actualLen > 0)
            box.cb(AsyncReadCompletion(bufferIndex: box.idx, status: err, actualLength: Int(actualLen), cancelledWithPartial: partialCancel))
        }, nil, box)
        if st != PAKON_USB_OK {
            Unmanaged<CallbackBox>.fromOpaque(box).release()
            return USBDevice.mapStatus(st, errBuf: [])
        }
        return nil
    }

    func abortPipe() {
        _ = pakon_usb_abort_pipe(handle, ep)
    }

    func clearHalt() {
        _ = pakon_usb_clear_halt(handle, ep)
    }
}

public final class USBDevice: @unchecked Sendable {
    private let stateLock = NSLock()
    private var handle: OpaquePointer?
    public let info: DevInfo
    public let hasImageEndpoint: Bool
    private var ringStream: RingStream?

    private init(handle: OpaquePointer, info: DevInfo) {
        self.handle = handle
        self.info = info
        self.hasImageEndpoint = pakon_usb_has_image_pipe(handle)
    }

    deinit {
        close()
    }

    public func close() {
        stateLock.lock()
        let stream = ringStream
        ringStream = nil
        let h = handle
        handle = nil
        stateLock.unlock()

        stream?.stop()
        if let h = h {
            pakon_usb_close(h)
        }
    }

    static func mapStatus(_ st: pakon_usb_status_t, errBuf: [CChar]) -> USBError {
        let msg = errBuf.isEmpty ? "" : String(cString: errBuf)
        switch st {
        case PAKON_USB_NO_DEVICE, PAKON_USB_DISCONNECTED:
            return .noDevice
        case PAKON_USB_TIMEOUT:
            return .timeout
        case PAKON_USB_CANCELLED:
            return .cancelled
        case PAKON_USB_STALL:
            return .stall
        case PAKON_USB_REFUSED:
            return .refused(msg.isEmpty ? "refused" : msg)
        default:
            return .usb(msg.isEmpty ? "IOKit error \(st.rawValue)" : msg)
        }
    }

    // MARK: - Discovery

    public static func list() throws -> [DevInfo] {
        var raw = [pakon_usb_dev_info_t](repeating: pakon_usb_dev_info_t(), count: 16)
        let count = pakon_usb_list(&raw, raw.count)
        if count < 0 {
            throw USBError.usb("IOKit USB enumeration failed")
        }
        let n = min(Int(count), raw.count)
        return (0..<n).map { i in
            let d = raw[i]
            return DevInfo(
                vid: d.vid,
                pid: d.pid,
                bus: String(format: "0x%08x", d.location_id),
                address: d.address,
                devClass: d.dev_class,
                version: d.bcd_device
            )
        }
    }

    public static func find() throws -> DevClass {
        let all = try list()
        if all.contains(where: { $0.isWarm }) {
            return .warm
        }
        if all.contains(where: { $0.isCold }) {
            return .cold
        }
        throw USBError.noDevice
    }

    public static func openWarm() throws -> USBDevice {
        try open(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.warmPid, claimInterface: true)
    }

    private static func open(vid: UInt16, pid: UInt16, claimInterface: Bool) throws -> USBDevice {
        var h: OpaquePointer?
        var rawInfo = pakon_usb_dev_info_t()
        var errBuf = [CChar](repeating: 0, count: 256)
        let st = pakon_usb_open(vid, pid, claimInterface, &h, &rawInfo, &errBuf, errBuf.count)
        guard st == PAKON_USB_OK, let handle = h else {
            throw mapStatus(st, errBuf: errBuf)
        }
        let info = DevInfo(
            vid: rawInfo.vid,
            pid: rawInfo.pid,
            bus: String(format: "0x%08x", rawInfo.location_id),
            address: rawInfo.address,
            devClass: rawInfo.dev_class,
            version: rawInfo.bcd_device
        )
        return USBDevice(handle: handle, info: info)
    }

    // MARK: - Transfers

    public func control(_ xfer: ControlXfer, timeoutMs: UInt32 = PakonUSBIDs.fx2TimeoutMs) throws -> Data {
        try USBPolicy.checkRequest(bmRequestType: xfer.requestType, request: xfer.request)
        if (xfer.requestType & 0x80) == 0 && xfer.data.count > Int(UInt16.max) {
            throw USBError.usb("control OUT payload too large: \(xfer.data.count) > \(UInt16.max)")
        }
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let h = handle else { throw USBError.noDevice }
        var errBuf = [CChar](repeating: 0, count: 256)
        var actual: UInt32 = 0

        if (xfer.requestType & 0x80) != 0 {
            var buf = [UInt8](repeating: 0, count: Int(xfer.length))
            let st = buf.withUnsafeMutableBytes { raw -> pakon_usb_status_t in
                let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                return pakon_usb_control(h, xfer.requestType, xfer.request, xfer.value, xfer.index, ptr, xfer.length, timeoutMs, &actual, &errBuf, errBuf.count)
            }
            if st != PAKON_USB_OK { throw Self.mapStatus(st, errBuf: errBuf) }
            return Data(buf.prefix(Int(actual)))
        } else {
            var outData = xfer.data
            let outLen = UInt16(outData.count)
            let st = outData.withUnsafeMutableBytes { raw -> pakon_usb_status_t in
                let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                return pakon_usb_control(h, xfer.requestType, xfer.request, xfer.value, xfer.index, ptr, outLen, timeoutMs, &actual, &errBuf, errBuf.count)
            }
            if st != PAKON_USB_OK { throw Self.mapStatus(st, errBuf: errBuf) }
            return Data()
        }
    }

    public func sendCmd(_ wire: Data, timeoutMs: UInt32 = 1000) throws -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let h = handle else { throw USBError.noDevice }
        var errBuf = [CChar](repeating: 0, count: 256)
        var actual: UInt32 = 0
        let st = wire.withUnsafeBytes { raw -> pakon_usb_status_t in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return pakon_usb_bulk_write(h, PakonUSBIDs.epCmdOut, ptr, UInt32(wire.count), timeoutMs, &actual, &errBuf, errBuf.count)
        }
        if st != PAKON_USB_OK { throw Self.mapStatus(st, errBuf: errBuf) }
        return Int(actual)
    }

    public func recvCmd(maxLength: Int, timeoutMs: UInt32 = 1000) throws -> Data {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let h = handle else { throw USBError.noDevice }
        let mps = Int(pakon_usb_max_packet_size(h, PakonUSBIDs.epCmdIn))
        let reqLen = USBPolicy.alignChunkSize(maxLength, maxPacketSize: mps)
        var buf = [UInt8](repeating: 0, count: reqLen)
        var errBuf = [CChar](repeating: 0, count: 256)
        var actual: UInt32 = 0
        let st = buf.withUnsafeMutableBytes { raw -> pakon_usb_status_t in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return pakon_usb_bulk_read(h, PakonUSBIDs.epCmdIn, ptr, UInt32(reqLen), timeoutMs, &actual, &errBuf, errBuf.count)
        }
        if st == PAKON_USB_TIMEOUT || st == PAKON_USB_CANCELLED {
            if actual > 0 {
                return Data(buf.prefix(min(Int(actual), maxLength)))
            }
            throw st == PAKON_USB_CANCELLED ? USBError.cancelled : USBError.timeout
        }
        if st != PAKON_USB_OK { throw Self.mapStatus(st, errBuf: errBuf) }
        if Int(actual) > maxLength {
            throw USBError.usb("cmd IN overflow: got \(actual) > \(maxLength)")
        }
        return Data(buf.prefix(Int(actual)))
    }

    public func startImageStream(chunkSize: Int, depth: Int = PakonUSBIDs.defaultRingDepth) throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let h = handle else { throw USBError.noDevice }
        guard hasImageEndpoint else { throw USBError.usb("device has no image IN endpoint (0x86)") }
        ringStream?.stop()
        ringStream = nil
        let mps = Int(pakon_usb_max_packet_size(h, PakonUSBIDs.epImageIn))
        let pipe = IOKitAsyncPipe(handle: h, ep: PakonUSBIDs.epImageIn, maxPacketSize: mps)
        ringStream = try RingStream(pipe: pipe, chunkSize: chunkSize, depth: depth)
    }

    public func stopImageStream() {
        stateLock.lock()
        let stream = ringStream
        ringStream = nil
        stateLock.unlock()

        stream?.stop()
    }

    public func recvImage(into dst: UnsafeMutableRawBufferPointer, timeoutMs: UInt32 = 5000) throws -> Int {
        stateLock.lock()
        if let stream = ringStream {
            stateLock.unlock()
            return try stream.read(into: dst, timeoutMs: timeoutMs)
        }
        defer { stateLock.unlock() }
        guard let h = handle else { throw USBError.noDevice }
        guard hasImageEndpoint else { throw USBError.usb("device has no image IN endpoint (0x86)") }
        let mps = Int(pakon_usb_max_packet_size(h, PakonUSBIDs.epImageIn))
        let reqLen = USBPolicy.alignChunkSize(dst.count, maxPacketSize: mps)
        var tmp = [UInt8](repeating: 0, count: reqLen)
        var errBuf = [CChar](repeating: 0, count: 256)
        var actual: UInt32 = 0
        let st = tmp.withUnsafeMutableBytes { raw -> pakon_usb_status_t in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return pakon_usb_bulk_read(h, PakonUSBIDs.epImageIn, ptr, UInt32(reqLen), timeoutMs, &actual, &errBuf, errBuf.count)
        }
        if st == PAKON_USB_TIMEOUT || st == PAKON_USB_CANCELLED {
            if actual > 0 {
                let take = min(Int(actual), dst.count)
                if let base = dst.baseAddress {
                    _ = tmp.withUnsafeBytes { memcpy(base, $0.baseAddress!, take) }
                }
                return take
            }
            throw st == PAKON_USB_CANCELLED ? USBError.cancelled : USBError.timeout
        }
        if st != PAKON_USB_OK { throw Self.mapStatus(st, errBuf: errBuf) }
        if Int(actual) > dst.count {
            throw USBError.usb("image IN overflow: got \(actual) > \(dst.count)")
        }
        if let base = dst.baseAddress, actual > 0 {
            _ = tmp.withUnsafeBytes { memcpy(base, $0.baseAddress!, Int(actual)) }
        }
        return Int(actual)
    }

    // MARK: - Firmware Loading

    public static func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: (String) -> Void = { _ in }) throws {
        let s1 = try String(contentsOf: stage1URL, encoding: .utf8)
        let main = try String(contentsOf: mainURL, encoding: .utf8)
        let seq = try FirmwareBuilder.build(stage1: s1, mainImage: main)
        log("firmware: built \(seq.xfers.count) transfers from HEX")
        try runFirmwareSequence(seq.xfers, personalityAt: seq.personalityAt, log: log)
    }

    public static func loadFirmwarePakfwFile(_ url: URL, log: (String) -> Void = { _ in }) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        let seq: FirmwareSequence
        do {
            seq = try FirmwareBuilder.parsePakfwStrict(text)
        } catch {
            throw USBError.firmware(error.localizedDescription)
        }
        log("firmware: parsed \(seq.xfers.count) transfers from \(url.lastPathComponent)")
        try runFirmwareSequence(seq.xfers, personalityAt: seq.personalityAt, log: log)
    }

    private static func runFirmwareSequence(_ xfers: [ControlXfer], personalityAt: Int?, log: (String) -> Void) throws {
        guard let personalityAt, xfers.indices.contains(personalityAt) else {
            throw USBError.firmware("firmware sequence missing valid personality read index")
        }
        for x in xfers {
            try USBPolicy.checkRequest(bmRequestType: x.requestType, request: x.request)
        }
        // Snapshot already-warm scanners before resetting the cold FX2; otherwise the
        // scanner we are booting can finish warm re-enumeration while the final CPUCS=0
        // control transfer winds down and get mistakenly excluded by waitForWarm().
        let preExistingWarmKeys = (try? Self.warmDeviceKeys(in: Self.list())) ?? []
        let dev = try open(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.coldPid, claimInterface: false)
        var closed = false
        defer {
            if !closed {
                dev.close()
            }
        }

        var personalityVerified = false
        for (i, x) in xfers.enumerated() {
            do {
                let reply = try dev.control(x, timeoutMs: PakonUSBIDs.fx2TimeoutMs)
                if i == personalityAt {
                    guard FirmwareBuilder.personalityIsF135([UInt8](reply)) else {
                        let hex = reply.map { String(format: "%02x", $0) }.joined(separator: " ")
                        throw USBError.firmware("unexpected scanner personality [\(hex)] (expected F235_AA07)")
                    }
                    personalityVerified = true
                    log("firmware: personality verified (F235_AA07)")
                }
            } catch let e as USBError {
                // The final CPUCS=0 transfers cause the FX2 to disconnect and re-enumerate mid-transfer.
                if i + 2 >= xfers.count {
                    log("firmware: device disconnected for warm re-enumeration")
                    break
                }
                throw e
            }
        }
        guard personalityVerified else {
            throw USBError.firmware("firmware sequence completed without verifying scanner personality")
        }
        closed = true
        dev.close()
        try waitForWarm(timeoutSeconds: 5.0, excludingKeys: preExistingWarmKeys)
        log("firmware: scanner re-enumerated warm (0F05:F135)")
    }

    public static func warmDeviceKey(for info: DevInfo) -> String {
        "\(info.bus):\(info.address)"
    }

    public static func warmDeviceKeys(in devices: [DevInfo]) -> Set<String> {
        Set(devices.filter { $0.isWarm }.map(warmDeviceKey))
    }

    public static func hasNewWarmDevice(in devices: [DevInfo], excludingKeys: Set<String>) -> Bool {
        devices.contains { $0.isWarm && !excludingKeys.contains(warmDeviceKey(for: $0)) }
    }

    public static func waitForWarm(timeoutSeconds: TimeInterval = 5.0, excludingKeys: Set<String> = []) throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if let devs = try? list(), hasNewWarmDevice(in: devs, excludingKeys: excludingKeys) {
                return
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw USBError.firmware("timed out waiting for warm scanner (0F05:F135)")
    }
}

public final class USBHotplugMonitor: @unchecked Sendable {
    private var monitor: OpaquePointer?
    private let callbackBox: Unmanaged<CallbackWrapper>

    public var isActive: Bool { monitor != nil }

    private final class CallbackWrapper {
        let onChange: @Sendable () -> Void
        init(_ onChange: @escaping @Sendable () -> Void) {
            self.onChange = onChange
        }
    }

    public init(onChange: @escaping @Sendable () -> Void) {
        let wrapper = CallbackWrapper(onChange)
        let box = Unmanaged.passRetained(wrapper)
        self.callbackBox = box
        self.monitor = pakon_usb_monitor_start({ ctx in
            guard let ctx = ctx else { return }
            let w = Unmanaged<CallbackWrapper>.fromOpaque(ctx).takeUnretainedValue()
            w.onChange()
        }, box.toOpaque())
    }

    deinit {
        if let m = monitor {
            pakon_usb_monitor_stop(m)
            monitor = nil
        }
        callbackBox.release()
    }
}
