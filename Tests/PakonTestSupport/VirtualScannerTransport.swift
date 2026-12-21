import Foundation
import PakonProto
import PakonUSB
import PakonScan
import PakonCoreScanner

private final class VirtualLinkHandle: ScannerLinkHandle, @unchecked Sendable {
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
            return VirtualLinkHandle(link: wrapped) {
                recorder.recordEvent(LinkTraceEvent(t: recorder.currentTime(), op: "close"))
                recorder.flush()
            }
        }
        return VirtualLinkHandle(link: inner)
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
