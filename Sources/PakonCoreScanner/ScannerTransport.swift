import Foundation
import PakonProto
import PakonUSB
import PakonScan
import PakonCoreBase

public enum ScannerTraceMode: Equatable, Sendable {
    case recording(directory: URL)
    case replaying(directory: URL)
    case failed(String)

    public var description: String {
        switch self {
        case .recording(let dir):
            return "Recording USB trace → \(dir.path)"
        case .replaying(let dir):
            return "Replaying USB trace ← \(dir.path)"
        case .failed(let message):
            return message
        }
    }
}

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

    var traceMode: ScannerTraceMode? { get }
    var isRecordingTrace: Bool { get }
    var traceModeDescription: String? { get }
    func recordScannerIdentity(model: ScannerModel?, serial: UInt32?, eepromArchived: Bool?)
    func recordActionStarted(_ action: LinkSessionAction)
    func recordActionCompleted(succeeded: Bool, bytesWritten: UInt64?, rawSha256: String?)
    func flushTrace()
}

public extension ScannerTransport {
    var traceMode: ScannerTraceMode? { nil }
    var isRecordingTrace: Bool { false }
    var traceModeDescription: String? { traceMode?.description }
    func recordScannerIdentity(model: ScannerModel?, serial: UInt32?, eepromArchived: Bool?) {}
    func recordActionStarted(_ action: LinkSessionAction) {}
    func recordActionCompleted(succeeded: Bool, bytesWritten: UInt64?, rawSha256: String?) {}
    func flushTrace() {}
}

public final class FailedTraceTransport: ScannerTransport, @unchecked Sendable {
    public let errorMessage: String

    public init(errorMessage: String) {
        self.errorMessage = errorMessage
    }

    public var traceMode: ScannerTraceMode? { .failed(errorMessage) }

    public func listDevices() throws -> [DevInfo] { [] }

    public func openWarm() throws -> ScannerLinkHandle {
        throw ScanError.param(errorMessage)
    }

    public func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws {
        throw ScanError.param(errorMessage)
    }

    public func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws {
        throw ScanError.param(errorMessage)
    }

    public func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? { nil }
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
    public let traceSetupError: String?

    public init(recorder: LinkTraceRecorder? = nil, traceSetupError: String? = nil) {
        self.recorder = recorder
        self.traceSetupError = traceSetupError
    }

    public var traceMode: ScannerTraceMode? {
        if let recorder {
            return .recording(directory: recorder.directory)
        }
        if let err = traceSetupError {
            return .failed("USB recording FAILED: \(err)")
        }
        return nil
    }

    public var isRecordingTrace: Bool { recorder != nil }

    public static func fromEnvironment(
        environment env: [String: String] = ProcessInfo.processInfo.environment
    ) -> ScannerTransport {
        if let rawReplayDir = env["PAKON_REPLAY_DIR"], !rawReplayDir.isEmpty {
            let expanded = (rawReplayDir as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            do {
                let transport = try ReplayScannerTransport(directory: url)
                AppLogger.shared.info("replay transport enabled from \(url.path)", category: "usb")
                return transport
            } catch {
                let msg = "PAKON_REPLAY_DIR failed (\(url.path)): \(error.localizedDescription)"
                AppLogger.shared.error(msg, category: "usb")
                fputs("ERROR: \(msg)\n", stderr)
                return FailedTraceTransport(errorMessage: msg)
            }
        }
        if let rawRecordDir = env["PAKON_RECORD_DIR"], !rawRecordDir.isEmpty {
            let expanded = (rawRecordDir as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            let maxBytes: UInt64?
            if let mbStr = env["PAKON_RECORD_MAX_IMAGE_MB"], let mb = UInt64(mbStr), mb > 0 {
                maxBytes = mb * 1024 * 1024
            } else {
                maxBytes = nil
            }
            do {
                let recorder = try LinkTraceRecorder(directory: url, maxImageBytes: maxBytes)
                AppLogger.shared.info("recording USB wire trace to \(url.path)", category: "usb")
                return LiveUSBTransport(recorder: recorder)
            } catch {
                let msg = "failed to initialize LinkTraceRecorder at \(url.path): \(error.localizedDescription)"
                AppLogger.shared.error(msg, category: "usb")
                fputs("ERROR: \(msg)\n", stderr)
                return LiveUSBTransport(recorder: nil, traceSetupError: msg)
            }
        }
        return LiveUSBTransport()
    }

    public func listDevices() throws -> [DevInfo] {
        let devs = try USBDevice.list()
        if let recorder, devs.contains(where: { $0.isCold }) {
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
        let monitor = USBHotplugMonitor(onChange: onEvent)
        return monitor.isActive ? monitor : nil
    }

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

public final class ReplayScannerTransport: ScannerTransport, @unchecked Sendable {
    public let replayer: LinkTraceReplayer
    public let strictCommandMatch: Bool

    private let lock = NSLock()
    private var isWarm: Bool
    private let bus: String
    private let address: UInt8

    public var traceMode: ScannerTraceMode? {
        .replaying(directory: replayer.directory)
    }

    public init(
        replayer: LinkTraceReplayer,
        strictCommandMatch: Bool = true,
        bus: String = "replay",
        address: UInt8 = 1
    ) {
        self.replayer = replayer
        self.strictCommandMatch = strictCommandMatch
        // Start cold whenever coldDetected is true (even if firmware was never loaded in the trace).
        self.isWarm = !replayer.manifest.coldDetected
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
        try replayer.expectBoundary(op: "open")
        let strictBounds = replayer.hasSessionBoundaries
        let link = ReplayingPakonLink(
            replayer: replayer,
            strictCommandMatch: strictCommandMatch,
            strictBoundaries: strictBounds
        )
        return WrappedLinkHandle(link: link) { [replayer] in
            replayer.consumeOptionalBoundary(op: "close")
        }
    }

    public func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws {
        log("firmware: replaying load from \(url.lastPathComponent)")
        replayer.consumeOptionalBoundary(op: "firmware")
        lock.lock()
        isWarm = true
        lock.unlock()
    }

    public func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws {
        log("firmware: replaying HEX load (\(stage1URL.lastPathComponent)+\(mainURL.lastPathComponent))")
        replayer.consumeOptionalBoundary(op: "firmware")
        lock.lock()
        isWarm = true
        lock.unlock()
    }

    public func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? {
        nil
    }
}
