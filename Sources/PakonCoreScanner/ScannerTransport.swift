import Foundation
import PakonProto
import PakonUSB
import PakonScan
import PakonCoreBase

public protocol ScannerLinkHandle: AnyObject, Sendable {
    var link: PakonLink { get }
    func close()
}

public protocol ScannerTransport: AnyObject, Sendable {
    func listDevices() throws -> [DevInfo]
    func openWarm() throws -> ScannerLinkHandle
    func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws
    func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws
    func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject?
}

private final class LiveLinkHandle: ScannerLinkHandle, @unchecked Sendable {
    private let device: USBDevice
    private let recorder: LinkTraceRecorder?
    let link: PakonLink
    private var closed = false
    private let lock = NSLock()

    init(device: USBDevice, recorder: LinkTraceRecorder?) {
        self.device = device
        self.recorder = recorder
        let base = device.link()
        if let recorder {
            recorder.recordEvent(LinkTraceEvent(t: recorder.currentTime(), op: "open", kind: "warm"))
            self.link = RecordingPakonLink(inner: base, recorder: recorder)
        } else {
            self.link = base
        }
    }

    func close() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()
        if let recorder {
            recorder.recordEvent(LinkTraceEvent(t: recorder.currentTime(), op: "close"))
            recorder.flush()
        }
        device.close()
    }

    deinit {
        close()
    }
}

public final class LiveUSBTransport: ScannerTransport, @unchecked Sendable {
    public let recorder: LinkTraceRecorder?

    public init(recorder: LinkTraceRecorder? = nil) {
        self.recorder = recorder
    }

    public static func fromEnvironment() -> ScannerTransport {
        let env = ProcessInfo.processInfo.environment
        if let replayDir = env["PAKON_REPLAY_DIR"], !replayDir.isEmpty {
            let url = URL(fileURLWithPath: replayDir)
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path),
               let transport = try? ReplayScannerTransport(directory: url) {
                AppLogger.shared.info("replay transport enabled from \(url.path)", category: "usb")
                return transport
            }
            AppLogger.shared.warn("PAKON_REPLAY_DIR set to \(url.path) but manifest.json missing or unreadable; falling back to live USB", category: "usb")
        }
        if let recordDir = env["PAKON_RECORD_DIR"], !recordDir.isEmpty {
            let url = URL(fileURLWithPath: recordDir)
            let maxBytes: UInt64?
            if let mbStr = env["PAKON_RECORD_MAX_IMAGE_MB"], let mb = UInt64(mbStr), mb > 0 {
                maxBytes = mb * 1024 * 1024
            } else {
                maxBytes = nil
            }
            if let recorder = try? LinkTraceRecorder(directory: url, maxImageBytes: maxBytes) {
                AppLogger.shared.info("recording USB wire trace to \(url.path)", category: "usb")
                return LiveUSBTransport(recorder: recorder)
            }
            AppLogger.shared.warn("failed to initialize LinkTraceRecorder at \(url.path); falling back to unrecorded USB", category: "usb")
        }
        return LiveUSBTransport()
    }

    public func listDevices() throws -> [DevInfo] {
        let devs = try USBDevice.list()
        if let recorder, let first = devs.first, first.isCold {
            recorder.updateManifest { $0.coldDetected = true }
        }
        return devs
    }

    public func openWarm() throws -> ScannerLinkHandle {
        let dev = try USBDevice.openWarm()
        return LiveLinkHandle(device: dev, recorder: recorder)
    }

    public func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws {
        try USBDevice.loadFirmwarePakfwFile(url, log: log)
        recorder?.recordEvent(LinkTraceEvent(
            t: recorder?.currentTime() ?? 0,
            op: "firmware",
            kind: "pakfw",
            source: url.lastPathComponent
        ))
        recorder?.updateManifest {
            $0.firmwareLoaded = true
            $0.firmwareSource = url.lastPathComponent
        }
        recorder?.flush()
    }

    public func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws {
        try USBDevice.loadFirmwareHexFiles(stage1URL: stage1URL, mainURL: mainURL, log: log)
        let source = "\(stage1URL.lastPathComponent)+\(mainURL.lastPathComponent)"
        recorder?.recordEvent(LinkTraceEvent(
            t: recorder?.currentTime() ?? 0,
            op: "firmware",
            kind: "hex",
            source: source
        ))
        recorder?.updateManifest {
            $0.firmwareLoaded = true
            $0.firmwareSource = source
        }
        recorder?.flush()
    }

    public func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? {
        USBHotplugMonitor(onChange: onEvent)
    }
}

private final class WrappedLinkHandle: ScannerLinkHandle, @unchecked Sendable {
    let link: PakonLink
    private let onClose: (() -> Void)?
    private var closed = false
    private let lock = NSLock()

    init(link: PakonLink, onClose: (() -> Void)? = nil) {
        self.link = link
        self.onClose = onClose
    }

    func close() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()
        onClose?()
    }

    deinit {
        close()
    }
}

public final class VirtualScannerTransport: ScannerTransport, @unchecked Sendable {
    public let config: VirtualScannerConfig
    public let recorder: LinkTraceRecorder?

    private let lock = NSLock()
    private var isWarm: Bool
    private let bus: String
    private let address: UInt8

    public init(
        config: VirtualScannerConfig,
        startCold: Bool = false,
        bus: String = "virtual",
        address: UInt8 = 1,
        recorder: LinkTraceRecorder? = nil
    ) {
        self.config = config
        self.recorder = recorder
        self.isWarm = !startCold
        self.bus = bus
        self.address = address
        if startCold {
            recorder?.updateManifest { $0.coldDetected = true }
        }
    }

    public func listDevices() throws -> [DevInfo] {
        lock.lock()
        let warm = isWarm
        lock.unlock()
        if warm {
            return [DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.warmPid, bus: bus, address: address, devClass: 0, version: 0)]
        }
        return [DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.coldPid, bus: bus, address: address, devClass: 0, version: 0)]
    }

    public func openWarm() throws -> ScannerLinkHandle {
        lock.lock()
        let warm = isWarm
        lock.unlock()
        guard warm else {
            throw USBError.noDevice
        }
        let inner = VirtualPakonLink(config: config)
        if let recorder {
            recorder.recordEvent(LinkTraceEvent(t: recorder.currentTime(), op: "open", kind: "virtual"))
            let wrapped = RecordingPakonLink(inner: inner, recorder: recorder)
            return WrappedLinkHandle(link: wrapped) {
                recorder.recordEvent(LinkTraceEvent(t: recorder.currentTime(), op: "close"))
                recorder.flush()
            }
        }
        return WrappedLinkHandle(link: inner)
    }

    public func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        let xfers = FirmwareBuilder.parsePakfw(text)
        log("firmware: built \(xfers.count) transfers from \(url.lastPathComponent)")
        log("firmware: scanner re-enumerated warm (virtual \(config.model.name))")
        lock.lock()
        isWarm = true
        lock.unlock()
        recorder?.recordEvent(LinkTraceEvent(
            t: recorder?.currentTime() ?? 0,
            op: "firmware",
            kind: "pakfw",
            source: url.lastPathComponent
        ))
        recorder?.updateManifest {
            $0.firmwareLoaded = true
            $0.firmwareSource = url.lastPathComponent
            $0.scannerModel = config.model.name
        }
        recorder?.flush()
    }

    public func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws {
        let stage1 = try String(contentsOf: stage1URL, encoding: .utf8)
        let main = try String(contentsOf: mainURL, encoding: .utf8)
        let seq = try FirmwareBuilder.build(stage1: stage1, mainImage: main)
        log("firmware: built \(seq.xfers.count) transfers from HEX")
        log("firmware: personality verified (virtual \(config.model.name))")
        log("firmware: scanner re-enumerated warm (virtual \(config.model.name))")
        lock.lock()
        isWarm = true
        lock.unlock()
        let source = "\(stage1URL.lastPathComponent)+\(mainURL.lastPathComponent)"
        recorder?.recordEvent(LinkTraceEvent(
            t: recorder?.currentTime() ?? 0,
            op: "firmware",
            kind: "hex",
            source: source
        ))
        recorder?.updateManifest {
            $0.firmwareLoaded = true
            $0.firmwareSource = source
            $0.scannerModel = config.model.name
        }
        recorder?.flush()
    }

    public func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? {
        nil
    }
}

public final class ReplayScannerTransport: ScannerTransport, @unchecked Sendable {
    public let replayer: LinkTraceReplayer
    public let strictCommandMatch: Bool

    private let lock = NSLock()
    private var isWarm: Bool
    private let bus: String
    private let address: UInt8

    public init(
        replayer: LinkTraceReplayer,
        strictCommandMatch: Bool = true,
        bus: String = "replay",
        address: UInt8 = 1
    ) {
        self.replayer = replayer
        self.strictCommandMatch = strictCommandMatch
        self.isWarm = !(replayer.manifest.coldDetected && replayer.manifest.firmwareLoaded)
        self.bus = bus
        self.address = address
    }

    public convenience init(directory: URL, strictCommandMatch: Bool = true) throws {
        self.init(replayer: try LinkTraceReplayer(directory: directory), strictCommandMatch: strictCommandMatch)
    }

    public func listDevices() throws -> [DevInfo] {
        lock.lock()
        let warm = isWarm
        lock.unlock()
        if warm {
            return [DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.warmPid, bus: bus, address: address, devClass: 0, version: 0)]
        }
        return [DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.coldPid, bus: bus, address: address, devClass: 0, version: 0)]
    }

    public func openWarm() throws -> ScannerLinkHandle {
        lock.lock()
        let warm = isWarm
        lock.unlock()
        guard warm else {
            throw USBError.noDevice
        }
        return WrappedLinkHandle(link: ReplayingPakonLink(replayer: replayer, strictCommandMatch: strictCommandMatch))
    }

    public func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws {
        log("firmware: replaying load from \(url.lastPathComponent)")
        lock.lock()
        isWarm = true
        lock.unlock()
    }

    public func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws {
        log("firmware: replaying HEX load (\(stage1URL.lastPathComponent)+\(mainURL.lastPathComponent))")
        lock.lock()
        isWarm = true
        lock.unlock()
    }

    public func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? {
        nil
    }
}
