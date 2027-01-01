import Foundation
import PakonProto
import PakonUSB
import PakonScan
import PakonCoreScanner

private final class VirtualLinkHandle: ScannerLinkHandle, @unchecked Sendable {
    let link: PakonLink
    private let onClose: (@Sendable () -> Void)?
    private var closed = false
    private let lock = NSLock()

    init(link: PakonLink, onClose: (@Sendable () -> Void)? = nil) {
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

private final class VirtualHotplugToken: Sendable {
    private let onDeinit: @Sendable () -> Void

    init(onDeinit: @escaping @Sendable () -> Void) {
        self.onDeinit = onDeinit
    }

    deinit {
        onDeinit()
    }
}

public final class VirtualScannerTransport: ScannerTransport, @unchecked Sendable {
    public let recorder: LinkTraceRecorder?

    private let lock = NSLock()
    private var _config: VirtualScannerConfig
    private var isWarm: Bool
    private var isDisconnected: Bool = false
    private var customDevices: [DevInfo]? = nil
    private var bus: String
    private var address: UInt8
    private var _faults: VirtualScannerFaults?
    private var _linkFactory: (@Sendable (VirtualScannerConfig) -> VirtualPakonLink)?
    private var _openedLinks: [VirtualPakonLink] = []
    private var hotplugHandlers: [UUID: @Sendable () -> Void] = [:]

    public var config: VirtualScannerConfig {
        lock.lock()
        defer { lock.unlock() }
        return _config
    }

    public var openedLinks: [VirtualPakonLink] {
        lock.lock()
        defer { lock.unlock() }
        return _openedLinks
    }

    public var lastOpenedLink: VirtualPakonLink? {
        lock.lock()
        defer { lock.unlock() }
        return _openedLinks.last
    }

    public init(
        config: VirtualScannerConfig,
        startCold: Bool = false,
        bus: String = "virtual",
        address: UInt8 = 1,
        recorder: LinkTraceRecorder? = nil,
        faults: VirtualScannerFaults? = nil,
        linkFactory: (@Sendable (VirtualScannerConfig) -> VirtualPakonLink)? = nil
    ) {
        self._config = config
        self.recorder = recorder
        self.isWarm = !startCold
        self.bus = bus
        self.address = address
        self._faults = faults
        self._linkFactory = linkFactory
        if startCold {
            recorder?.updateManifest { $0.coldDetected = true }
        }
    }

    // MARK: - Dynamic State Controls

    public func setDisconnected() {
        lock.lock()
        customDevices = nil
        isDisconnected = true
        isWarm = false
        lock.unlock()
    }

    public func setWarm(bus: String? = nil, address: UInt8? = nil) {
        lock.lock()
        customDevices = nil
        isDisconnected = false
        isWarm = true
        if let bus { self.bus = bus }
        if let address { self.address = address }
        lock.unlock()
    }

    public func setCold(bus: String? = nil, address: UInt8? = nil) {
        lock.lock()
        customDevices = nil
        isDisconnected = false
        isWarm = false
        if let bus { self.bus = bus }
        if let address { self.address = address }
        lock.unlock()
    }

    public func setDevices(_ devices: [DevInfo]) {
        lock.lock()
        customDevices = devices
        isDisconnected = devices.isEmpty
        isWarm = devices.contains(where: { $0.isWarm })
        lock.unlock()
    }

    public func setConfig(_ newConfig: VirtualScannerConfig) {
        lock.lock()
        _config = newConfig
        lock.unlock()
    }

    public func setFaults(_ faults: VirtualScannerFaults?) {
        lock.lock()
        _faults = faults
        lock.unlock()
    }

    public func setLinkFactory(_ factory: (@Sendable (VirtualScannerConfig) -> VirtualPakonLink)?) {
        lock.lock()
        _linkFactory = factory
        lock.unlock()
    }

    public func triggerHotplug() {
        lock.lock()
        let handlers = Array(hotplugHandlers.values)
        lock.unlock()
        for handler in handlers {
            handler()
        }
    }

    // MARK: - ScannerTransport

    public func listDevices() throws -> [DevInfo] {
        lock.lock()
        let custom = customDevices
        let disconnected = isDisconnected
        let warm = isWarm
        let currentBus = bus
        let currentAddress = address
        lock.unlock()

        if let custom {
            return custom
        }
        if disconnected {
            return []
        }
        if warm {
            return [DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.warmPid, bus: currentBus, address: currentAddress, devClass: 0, version: 0)]
        }
        return [DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.coldPid, bus: currentBus, address: currentAddress, devClass: 0, version: 0)]
    }

    public func openWarm() throws -> ScannerLinkHandle {
        lock.lock()
        let warm: Bool
        if let custom = customDevices {
            warm = custom.contains(where: { $0.isWarm })
        } else {
            warm = !isDisconnected && isWarm
        }
        let currentConfig = _config
        let currentFaults = _faults
        let factory = _linkFactory
        lock.unlock()

        guard warm else {
            throw USBError.noDevice
        }
        let inner = factory?(currentConfig) ?? VirtualPakonLink(config: currentConfig, faults: currentFaults)
        lock.lock()
        _openedLinks.append(inner)
        lock.unlock()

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
        let seq = try FirmwareBuilder.parsePakfwStrict(text)
        let modelName = config.model.name
        log("firmware: built \(seq.xfers.count) transfers from \(url.lastPathComponent)")
        log("firmware: scanner re-enumerated warm (virtual \(modelName))")
        lock.lock()
        customDevices = nil
        isDisconnected = false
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
            $0.scannerModel = modelName
        }
        recorder?.flush()
    }

    public func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws {
        let stage1 = try String(contentsOf: stage1URL, encoding: .utf8)
        let main = try String(contentsOf: mainURL, encoding: .utf8)
        let seq = try FirmwareBuilder.build(stage1: stage1, mainImage: main)
        let modelName = config.model.name
        log("firmware: built \(seq.xfers.count) transfers from HEX")
        log("firmware: personality verified (virtual \(modelName))")
        log("firmware: scanner re-enumerated warm (virtual \(modelName))")
        lock.lock()
        customDevices = nil
        isDisconnected = false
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
            $0.scannerModel = modelName
        }
        recorder?.flush()
    }

    public func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? {
        let id = UUID()
        lock.lock()
        hotplugHandlers[id] = onEvent
        lock.unlock()
        return VirtualHotplugToken { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.hotplugHandlers.removeValue(forKey: id)
            self.lock.unlock()
        }
    }

    public var traceMode: ScannerTraceMode? {
        recorder.map { .recording(directory: $0.directory) }
    }

    public var isRecordingTrace: Bool { recorder != nil }

    public func recordScannerIdentity(model: ScannerModel?, serial: UInt32?, eepromArchived: Bool?) {
        guard let recorder else { return }
        recorder.updateManifest { m in
            if let model { m.scannerModel = model.name }
            if let serial { m.serial = serial }
            if let eepromArchived { m.eepromArchived = eepromArchived }
        }
    }

    public func recordActionStarted(_ action: LinkSessionAction) {
        guard let recorder else { return }
        recorder.updateManifest { m in
            var list = m.actions ?? []
            list.append(action)
            m.actions = list
        }
        recorder.flush()
    }

    public func recordActionCompleted(succeeded: Bool, bytesWritten: UInt64?, rawSha256: String?) {
        guard let recorder else { return }
        recorder.updateManifest { m in
            guard var list = m.actions, !list.isEmpty else { return }
            list[list.count - 1].succeeded = succeeded
            if let bytesWritten { list[list.count - 1].expectedRawBytes = bytesWritten }
            if let rawSha256 { list[list.count - 1].expectedRawSha256 = rawSha256 }
            m.actions = list
        }
        recorder.flush()
    }

    public func flushTrace() {
        recorder?.flush()
    }
}
