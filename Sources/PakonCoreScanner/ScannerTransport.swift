import Foundation
import Synchronization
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

public final class FailedTraceTransport: ScannerTransport, Sendable {
    public let errorMessage: String

    public init(errorMessage: String) {
        self.errorMessage = errorMessage
    }

    public var traceMode: ScannerTraceMode? { .failed(errorMessage) }

    public func listDevices() throws(ScanError) -> [DevInfo] { [] }

    public func openWarm() throws(ScanError) -> ScannerLinkHandle {
        throw .param(errorMessage)
    }

    public func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws(ScanError) {
        throw .param(errorMessage)
    }

    public func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws(ScanError) {
        throw .param(errorMessage)
    }

    public func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? { nil }
}

private final class LiveLinkHandle: ScannerLinkHandle, Sendable {
    private let device: USBDevice
    private let deviceLink: USBDeviceLink
    private let closed = Atomic<Bool>(false)

    var link: PakonLink { deviceLink }

    init(device: USBDevice) {
        self.device = device
        self.deviceLink = device.link()
    }

    func close() {
        let wasClosed = closed.exchange(true, ordering: .acquiringAndReleasing)
        guard !wasClosed else { return }
        device.close()
    }

    deinit {
        close()
    }
}

private final class RecordingLinkHandle: ScannerLinkHandle, @unchecked Sendable {
    private let inner: ScannerLinkHandle
    private let recorder: LinkTraceRecorder
    let link: PakonLink
    private let closed = Atomic<Bool>(false)

    init(inner: ScannerLinkHandle, recorder: LinkTraceRecorder, openKind: String) {
        self.inner = inner
        self.recorder = recorder
        recorder.recordEvent(LinkTraceEvent(t: recorder.currentTime(), op: "open", kind: openKind))
        self.link = RecordingPakonLink(inner: inner.link, recorder: recorder)
    }

    func close() {
        let wasClosed = closed.exchange(true, ordering: .acquiringAndReleasing)
        guard !wasClosed else { return }
        recorder.recordEvent(LinkTraceEvent(t: recorder.currentTime(), op: "close"))
        recorder.flush()
        inner.close()
    }

    deinit {
        close()
    }
}

/// Pure live USB transport with no trace-recording branches on the hot path.
public final class LiveUSBTransport: ScannerTransport, Sendable {
    public let traceSetupError: String?

    public init(traceSetupError: String? = nil) {
        self.traceSetupError = traceSetupError
    }

    public var traceMode: ScannerTraceMode? {
        traceSetupError.map { .failed("USB recording FAILED: \($0)") }
    }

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
                return RecordingScannerTransport(wrapping: LiveUSBTransport(), recorder: recorder)
            } catch {
                let msg = "failed to initialize LinkTraceRecorder at \(url.path): \(error.localizedDescription)"
                AppLogger.shared.error(msg, category: "usb")
                fputs("ERROR: \(msg)\n", stderr)
                return LiveUSBTransport(traceSetupError: msg)
            }
        }
        return LiveUSBTransport()
    }

    public func listDevices() throws(ScanError) -> [DevInfo] {
        do {
            return try USBDevice.list()
        } catch {
            throw ScanError.from(error)
        }
    }

    public func openWarm() throws(ScanError) -> ScannerLinkHandle {
        do {
            let dev = try USBDevice.openWarm()
            return LiveLinkHandle(device: dev)
        } catch {
            throw ScanError.from(error)
        }
    }

    public func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws(ScanError) {
        do {
            try USBDevice.loadFirmwarePakfwFile(url, log: log)
        } catch {
            throw ScanError.from(error)
        }
    }

    public func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws(ScanError) {
        do {
            try USBDevice.loadFirmwareHexFiles(stage1URL: stage1URL, mainURL: mainURL, log: log)
        } catch {
            throw ScanError.from(error)
        }
    }

    public func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? {
        let monitor = USBHotplugMonitor(onChange: onEvent)
        return monitor.isActive ? monitor : nil
    }
}

/// Decorator adding wire/session trace recording around any `ScannerTransport`.
public final class RecordingScannerTransport: ScannerTransport, Sendable {
    public let base: ScannerTransport
    public let recorder: LinkTraceRecorder
    private let openKind: String

    public init(wrapping base: ScannerTransport, recorder: LinkTraceRecorder, openKind: String = "warm") {
        self.base = base
        self.recorder = recorder
        self.openKind = openKind
    }

    public var traceMode: ScannerTraceMode? {
        .recording(directory: recorder.directory)
    }

    public var isRecordingTrace: Bool { true }

    public func listDevices() throws -> [DevInfo] {
        let devs = try base.listDevices()
        if devs.contains(where: { $0.isCold }) {
            recorder.updateManifest { $0.coldDetected = true }
        }
        return devs
    }

    public func openWarm() throws -> ScannerLinkHandle {
        let inner = try base.openWarm()
        return RecordingLinkHandle(inner: inner, recorder: recorder, openKind: openKind)
    }

    public func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws {
        try base.loadFirmwarePakfwFile(url, log: log)
        recorder.recordEvent(LinkTraceEvent(
            t: recorder.currentTime(),
            op: "firmware",
            kind: "pakfw",
            source: url.lastPathComponent
        ))
        recorder.updateManifest {
            $0.firmwareLoaded = true
            $0.firmwareSource = url.lastPathComponent
        }
        recorder.flush()
    }

    public func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws {
        try base.loadFirmwareHexFiles(stage1URL: stage1URL, mainURL: mainURL, log: log)
        let source = "\(stage1URL.lastPathComponent)+\(mainURL.lastPathComponent)"
        recorder.recordEvent(LinkTraceEvent(
            t: recorder.currentTime(),
            op: "firmware",
            kind: "hex",
            source: source
        ))
        recorder.updateManifest {
            $0.firmwareLoaded = true
            $0.firmwareSource = source
        }
        recorder.flush()
    }

    public func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? {
        base.startHotplugMonitor(onEvent: onEvent)
    }

    public func recordScannerIdentity(model: ScannerModel?, serial: UInt32?, eepromArchived: Bool?) {
        recorder.updateManifest { m in
            if let model { m.scannerModel = model.name }
            if let serial { m.serial = serial }
            if let eepromArchived { m.eepromArchived = eepromArchived }
        }
    }

    public func recordActionStarted(_ action: LinkSessionAction) {
        recorder.updateManifest { m in
            var list = m.actions ?? []
            list.append(action)
            m.actions = list
        }
        recorder.flush()
    }

    public func recordActionCompleted(succeeded: Bool, bytesWritten: UInt64?, rawSha256: String?) {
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
        recorder.flush()
    }
}

private final class ReplayLinkHandle: ScannerLinkHandle, Sendable {
    private let replayingLink: ReplayingPakonLink
    private let onClose: @Sendable () -> Void
    private let closed = Atomic<Bool>(false)

    var link: PakonLink { replayingLink }

    init(link: ReplayingPakonLink, onClose: @escaping @Sendable () -> Void) {
        self.replayingLink = link
        self.onClose = onClose
    }

    func close() {
        let wasClosed = closed.exchange(true, ordering: .acquiringAndReleasing)
        guard !wasClosed else { return }
        onClose()
    }

    deinit {
        close()
    }
}

public final class ReplayScannerTransport: ScannerTransport, Sendable {
    public let replayer: LinkTraceReplayer
    public let strictCommandMatch: Bool

    private let isWarm: Atomic<Bool>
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
        self.isWarm = Atomic(!replayer.manifest.coldDetected)
        self.bus = bus
        self.address = address
    }

    public convenience init(directory: URL, strictCommandMatch: Bool = true) throws {
        self.init(replayer: try LinkTraceReplayer(directory: directory), strictCommandMatch: strictCommandMatch)
    }

    public func listDevices() throws(ScanError) -> [DevInfo] {
        let pid = isWarm.load(ordering: .acquiring) ? PakonUSBIDs.warmPid : PakonUSBIDs.coldPid
        return [DevInfo(vid: PakonUSBIDs.vid, pid: pid, bus: bus, address: address, devClass: 0, version: 0)]
    }

    public func openWarm() throws(ScanError) -> ScannerLinkHandle {
        guard isWarm.load(ordering: .acquiring) else {
            throw .noDevice
        }
        try replayer.expectBoundary(op: "open")
        let strictBounds = replayer.hasSessionBoundaries
        let link = ReplayingPakonLink(
            replayer: replayer,
            strictCommandMatch: strictCommandMatch,
            strictBoundaries: strictBounds
        )
        let replayerRef = replayer
        return ReplayLinkHandle(link: link) {
            replayerRef.consumeOptionalBoundary(op: "close")
        }
    }

    public func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws(ScanError) {
        log("firmware: replaying load from \(url.lastPathComponent)")
        replayer.consumeOptionalBoundary(op: "firmware")
        isWarm.store(true, ordering: .releasing)
    }

    public func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws(ScanError) {
        log("firmware: replaying HEX load (\(stage1URL.lastPathComponent)+\(mainURL.lastPathComponent))")
        replayer.consumeOptionalBoundary(op: "firmware")
        isWarm.store(true, ordering: .releasing)
    }

    public func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? {
        nil
    }
}
