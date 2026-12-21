import Foundation
import CoreGraphics
import Combine
import PakonProto
import PakonUSB
import PakonScan
import PakonImageCore
import PakonImageLive
import PakonCoreBase

public enum ScannerPresence: Equatable, Sendable {
    case disconnected
    case cold(bus: String, address: UInt8)
    case warm(bus: String, address: UInt8, model: ScannerModel?, serial: UInt32?, foreignFirmware: Bool)

    public var isConnected: Bool {
        if case .disconnected = self { return false }
        return true
    }

    public var isWarm: Bool {
        if case .warm = self { return true }
        return false
    }

    public var isCold: Bool {
        if case .cold = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .disconnected:
            return "No scanner"
        case .cold:
            return "Cold bootloader"
        case .warm(_, _, let model, let serial, let foreign):
            let m = model?.name ?? "Pakon"
            let s = serial.map { " #\($0)" } ?? ""
            return foreign ? "\(m)\(s) (foreign fw)" : "\(m)\(s)"
        }
    }
}

public enum ScannerOperationKind: String, Sendable {
    case idle
    case firmware
    case scanning
    case ejecting
    case calibrating
    case readingEeprom
}

public enum ScanPhase: String, Sendable {
    case idle
    case warmingLamp
    case calibrating
    case waitingForFilm
    case scanning
    case stripReady
    case ejecting

    public var displayLabel: String {
        switch self {
        case .idle: return "Idle"
        case .warmingLamp: return "Lamp Warmup"
        case .calibrating: return "Calibrating"
        case .waitingForFilm: return "Feed Film"
        case .scanning: return "Scanning"
        case .stripReady: return "Strip Ready"
        case .ejecting: return "Ejecting"
        }
    }
}

public enum CalibrationCacheStatus: Equatable, Sendable {
    case cached(ageMinutes: Int, refreshDue: Bool)
    case missing
    case unavailable

    public var displayLabel: String {
        switch self {
        case .cached(let mins, let refreshDue):
            if refreshDue { return "Refresh due (\(mins)m ago)" }
            if mins < 1 { return "Cal cached · just now" }
            return "Cal cached · \(mins)m ago"
        case .missing: return "Will calibrate"
        case .unavailable: return "No EEPROM"
        }
    }
}

public struct LogLine: Identifiable, Sendable {
    public let id: UInt64
    public let text: String

    public init(id: UInt64, text: String) {
        self.id = id
        self.text = text
    }
}

@MainActor
public final class LivePreviewState: ObservableObject {
    @Published public private(set) var image: CGImage?
    @Published public private(set) var seq: UInt64 = 0

    public init() {}

    public func reset() {
        image = nil
        seq = 0
    }

    public func update(image: CGImage, seq: UInt64) {
        self.image = image
        self.seq = seq
    }

    public func setMock(image: CGImage?) {
        self.image = image
        if image == nil {
            self.seq = 0
        }
    }
}

public final class LivePreviewPump: @unchecked Sendable {
    private let renderQueue: DispatchQueue
    private let minFrameIntervalNs: UInt64
    private let render: @Sendable (@escaping @Sendable (UInt64) -> Void) -> Void
    private let lock = NSLock()
    private var latestSeq: UInt64 = 0
    private var _renderedSeq: UInt64 = 0
    private var renderInFlight = false
    private var paceScheduled = false
    private var paceWorkItem: DispatchWorkItem?
    private var lastRenderStartNs: UInt64 = 0
    private var hasStartedRender = false
    private var cancelled = false

    public var renderedSeq: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _renderedSeq
    }

    public init(
        renderQueue: DispatchQueue,
        minFrameIntervalNs: UInt64 = 16_000_000,
        render: @escaping @Sendable (@escaping @Sendable (UInt64) -> Void) -> Void
    ) {
        self.renderQueue = renderQueue
        self.minFrameIntervalNs = minFrameIntervalNs
        self.render = render
    }

    public func notify(seq: UInt64) {
        lock.lock()
        latestSeq = max(latestSeq, seq)
        maybeScheduleLocked()
        lock.unlock()
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        paceScheduled = false
        let work = paceWorkItem
        paceWorkItem = nil
        lock.unlock()
        work?.cancel()
    }

    private func completeDelivery(deliveredSeq: UInt64) {
        lock.lock()
        renderInFlight = false
        _renderedSeq = max(_renderedSeq, deliveredSeq)
        maybeScheduleLocked()
        lock.unlock()
    }

    private func maybeScheduleLocked() {
        guard !cancelled, !renderInFlight, !paceScheduled, latestSeq > _renderedSeq else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = hasStartedRender && now >= lastRenderStartNs ? (now - lastRenderStartNs) : minFrameIntervalNs
        if elapsed >= minFrameIntervalNs {
            dispatchRenderLocked(now: now)
        } else {
            schedulePaceLocked(delayNs: minFrameIntervalNs - elapsed)
        }
    }

    private func dispatchRenderLocked(now: UInt64) {
        renderInFlight = true
        hasStartedRender = true
        lastRenderStartNs = now
        let attemptedSeq = latestSeq
        let renderBlock = render
        renderQueue.async { [weak self] in
            renderBlock { [weak self] deliveredSeq in
                self?.completeDelivery(deliveredSeq: max(deliveredSeq, attemptedSeq))
            }
        }
    }

    private func schedulePaceLocked(delayNs: UInt64) {
        paceScheduled = true
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.paceScheduled = false
            self.paceWorkItem = nil
            guard !self.cancelled, !self.renderInFlight, self.latestSeq > self._renderedSeq else {
                self.lock.unlock()
                return
            }
            let now = DispatchTime.now().uptimeNanoseconds
            self.dispatchRenderLocked(now: now)
            self.lock.unlock()
        }
        paceWorkItem = item
        let clampedDelay = Int(min(delayNs, UInt64(Int.max)))
        renderQueue.asyncAfter(deadline: .now() + .nanoseconds(clampedDelay), execute: item)
    }
}

@MainActor
public final class ScanTelemetryState: ObservableObject {
    @Published public private(set) var scanPhase: ScanPhase = .idle
    @Published public private(set) var scanBytesWritten: UInt64 = 0
    @Published public private(set) var scanRowsApprox: Int = 0
    @Published public private(set) var scanStripCount: Int = 0
    @Published public private(set) var liveDxLabel: String? = nil

    public init() {}

    public func reset() {
        setScanPhase(.idle)
        setScanBytesWritten(0)
        setScanRowsApprox(0)
        setScanStripCount(0)
        setLiveDxLabel(nil)
    }

    public func setScanPhase(_ next: ScanPhase) {
        if scanPhase != next {
            scanPhase = next
        }
    }

    public func setScanBytesWritten(_ next: UInt64) {
        if scanBytesWritten != next {
            scanBytesWritten = next
        }
    }

    public func setScanRowsApprox(_ next: Int) {
        if scanRowsApprox != next {
            scanRowsApprox = next
        }
    }

    public func setScanStripCount(_ next: Int) {
        if scanStripCount != next {
            scanStripCount = next
        }
    }

    public func setLiveDxLabel(_ next: String?) {
        if liveDxLabel != next {
            liveDxLabel = next
        }
    }

    public func applyProgress(
        phase: ScanPhase,
        bytesWritten: UInt64,
        rowsApprox: Int,
        stripCount: Int,
        dxLabel: String?
    ) {
        setScanPhase(phase)
        if bytesWritten > scanBytesWritten {
            scanBytesWritten = bytesWritten
        }
        if rowsApprox > scanRowsApprox {
            scanRowsApprox = rowsApprox
        }
        if stripCount > scanStripCount {
            scanStripCount = stripCount
        }
        if let dxLabel {
            setLiveDxLabel(dxLabel)
        }
    }

    public func setMock(
        scanPhase: ScanPhase,
        scanBytesWritten: UInt64,
        scanRowsApprox: Int,
        scanStripCount: Int,
        liveDxLabel: String?
    ) {
        setScanPhase(scanPhase)
        setScanBytesWritten(scanBytesWritten)
        setScanRowsApprox(scanRowsApprox)
        setScanStripCount(scanStripCount)
        setLiveDxLabel(liveDxLabel)
    }
}

@MainActor
public final class ScannerManager: ObservableObject {
    @Published public private(set) var presence: ScannerPresence = .disconnected
    @Published public private(set) var operation: ScannerOperationKind = .idle
    @Published public private(set) var logLines: [LogLine] = []
    @Published public private(set) var statusText: String = "Scanner not connected"
    @Published public private(set) var lastScanURL: URL?
    @Published public private(set) var eepromArchives: [URL] = []
    @Published public private(set) var calibrationStatus: CalibrationCacheStatus = .unavailable

    public var logs: [String] { logLines.map(\.text) }

    public let telemetry = ScanTelemetryState()
    public var scanPhase: ScanPhase { telemetry.scanPhase }
    public var scanBytesWritten: UInt64 { telemetry.scanBytesWritten }
    public var scanRowsApprox: Int { telemetry.scanRowsApprox }
    public var scanStripCount: Int { telemetry.scanStripCount }
    public var liveDxLabel: String? { telemetry.liveDxLabel }

    @Published public var scanFilm: FilmKind = .c41 {
        didSet {
            if oldValue != scanFilm {
                if (scanFilm == .bw || scanFilm == .bwc41) && scanIr {
                    scanIr = false
                } else {
                    refreshCalibrationStatus()
                }
            }
        }
    }
    @Published public var scanIr: Bool = true {
        didSet {
            if (scanFilm == .bw || scanFilm == .bwc41) && scanIr {
                scanIr = false
                return
            }
            if oldValue != scanIr {
                refreshCalibrationStatus()
            }
        }
    }
    @Published public var scanStrips: Bool = false
    @Published public var scanRecalibrate: Bool = false
    @Published public var scanIgnoreLamp: Bool = false
    @Published public var scanRollPrefix: String = ""

    public let livePreview = LivePreviewState()
    public var liveImage: CGImage? { livePreview.image }
    public var liveSeq: UInt64 { livePreview.seq }

    public let paths: AppPaths
    public let transport: ScannerTransport
    private let audioCuePlayer: AudioCuePlaying
    private let audioCuesEnabledProvider: (@MainActor () -> Bool)?
    private let workDirProvider: (@MainActor () -> URL)?
    private let onFirmwareLoadRecorded: (@Sendable (FirmwareLoadRecord) -> Void)?

    private let usbQueue = DispatchQueue(label: "pakon.usb.ops", qos: .userInitiated)
    private let liveRenderQueue = DispatchQueue(label: "pakon.live.render", qos: .userInitiated)
    private var hotplug: AnyObject?
    private var pollTimer: Timer?
    private var stopFlag = AtomicFlag(false)
    private var checkedWarmKeys: Set<String> = []
    private var scanSessionID: UInt64 = 0
    private var activeLivePump: LivePreviewPump?
    private var nextLogID: UInt64 = 0
    private var lastDeviceSig: String = "<uninitialized>"
    private var playedWaitingCue = false
    private final class OpTracker: @unchecked Sendable {
        private let lock = NSLock()
        let group = DispatchGroup()
        private var activeCount = 0

        func enter() {
            lock.lock()
            activeCount += 1
            group.enter()
            lock.unlock()
        }

        func leave() {
            lock.lock()
            activeCount = max(0, activeCount - 1)
            lock.unlock()
            group.leave()
        }

        var isActive: Bool {
            lock.lock()
            defer { lock.unlock() }
            return activeCount > 0
        }
    }

    private final class PendingLogBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        private var latestStatus: String?
        private var flushScheduled = false
        private var lastFlushNs: UInt64 = 0
        private var workItem: DispatchWorkItem?
        private let intervalNs: UInt64 = 100_000_000

        func append(_ line: String, scheduleFlush: @escaping @Sendable () -> Void) {
            lock.lock()
            lines.append(line)
            if lines.count > 400 {
                lines.removeFirst(lines.count - 400)
            }
            latestStatus = line
            guard !flushScheduled else {
                lock.unlock()
                return
            }
            flushScheduled = true
            let now = DispatchTime.now().uptimeNanoseconds
            let elapsed = (lastFlushNs > 0 && now >= lastFlushNs) ? (now - lastFlushNs) : intervalNs
            let delayNs = elapsed >= intervalNs ? 0 : (intervalNs - elapsed)
            let item = DispatchWorkItem {
                scheduleFlush()
            }
            workItem = item
            lock.unlock()
            if delayNs == 0 {
                DispatchQueue.main.async(execute: item)
            } else {
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + .nanoseconds(Int(min(delayNs, UInt64(Int.max)))),
                    execute: item
                )
            }
        }

        func drain() -> (lines: [String], latestStatus: String?) {
            lock.lock()
            let out = lines
            let status = latestStatus
            lines.removeAll(keepingCapacity: true)
            latestStatus = nil
            flushScheduled = false
            lastFlushNs = DispatchTime.now().uptimeNanoseconds
            let pending = workItem
            workItem = nil
            lock.unlock()
            pending?.cancel()
            return (out, status)
        }

        func clear() {
            lock.lock()
            lines.removeAll()
            latestStatus = nil
            flushScheduled = false
            let pending = workItem
            workItem = nil
            lock.unlock()
            pending?.cancel()
        }
    }

    private let opTracker = OpTracker()
    private let logBuffer = PendingLogBuffer()

    nonisolated private static func makeStampFormatter() -> DateFormatter {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        return fmt
    }

    public var hasActiveHardwareOperation: Bool {
        operation != .idle
    }

    public init(
        paths: AppPaths,
        transport: ScannerTransport = LiveUSBTransport.fromEnvironment(),
        initialFilm: FilmKind = .c41,
        initialIr: Bool = true,
        audioCuePlayer: AudioCuePlaying = NoopAudioCuePlayer(),
        audioCuesEnabledProvider: (@MainActor () -> Bool)? = nil,
        workDirProvider: (@MainActor () -> URL)? = nil,
        onFirmwareLoadRecorded: (@Sendable (FirmwareLoadRecord) -> Void)? = nil
    ) {
        self.paths = paths
        self.transport = transport
        self.audioCuePlayer = audioCuePlayer
        self.audioCuesEnabledProvider = audioCuesEnabledProvider
        self.workDirProvider = workDirProvider
        self.onFirmwareLoadRecorded = onFirmwareLoadRecorded
        self.scanFilm = initialFilm
        self.scanIr = initialIr
        reloadArchives()
    }

    public func startMonitoring() {
        pollTimer?.invalidate()
        pollTimer = nil
        hotplug = nil
        AppLogger.shared.info("usb monitoring started", category: "usb")
        hotplug = transport.startHotplugMonitor { [weak self] in
            AppLogger.shared.debug("usb hotplug event received", category: "usb")
            Task { @MainActor [weak self] in
                self?.refreshDevices(verbose: true)
            }
        }
        let pollInterval: TimeInterval = (hotplug != nil) ? 15.0 : 3.0
        pollTimer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshDevices(verbose: false)
            }
        }
        refreshDevices(verbose: true)
    }

    public func stopMonitoring() {
        AppLogger.shared.info("usb monitoring stopped", category: "usb")
        pollTimer?.invalidate()
        pollTimer = nil
        hotplug = nil
    }

    public func reloadArchives() {
        eepromArchives = RollEnv.archives(in: paths.eepromDir)
        refreshCalibrationStatus()
    }

    private func setStatusText(_ text: String) {
        if statusText != text {
            statusText = text
        }
    }

    private func setCalibrationStatus(_ next: CalibrationCacheStatus) {
        if calibrationStatus != next {
            calibrationStatus = next
        }
    }

    public func refreshCalibrationStatus(film: FilmKind? = nil, base: UInt32 = 16, ir: Bool? = nil) {
        let effectiveBase: UInt32 = 16
        _ = base
        let f = film ?? scanFilm
        let useIr = ir ?? scanIr
        guard let dir = RollEnv.findEepromDir(eepromRoot: paths.eepromDir),
              let eep = SessionOps.loadEepromArchive(dir) else {
            setCalibrationStatus(.unavailable)
            return
        }
        guard let url = CalCache.path(dir: dir, film: f, base: effectiveBase, ir: useIr),
              let rec = CalCache.load(
                  from: url,
                  serial: eep.serial,
                  offset: UInt32(eep.base(.b16).offset),
                  film: f,
                  linePx: 0
              ) else {
            setCalibrationStatus(.missing)
            return
        }
        let now = Int64(Date().timeIntervalSince1970)
        let action = CalCache.needed(now: now, when: rec.when, whenFull: rec.whenFull)
        let ageMinutes = max(0, Int((now - rec.when) / 60))
        switch action {
        case .reuse:
            setCalibrationStatus(.cached(ageMinutes: ageMinutes, refreshDue: false))
        case .refresh:
            setCalibrationStatus(.cached(ageMinutes: ageMinutes, refreshDue: true))
        case .full:
            setCalibrationStatus(.missing)
        }
    }

    nonisolated public func appendLog(_ line: String) {
        AppLogger.shared.info(line, category: "hw")
        logBuffer.append(line) { [weak self] in
            Task { @MainActor [weak self] in
                self?.flushPendingLogs()
            }
        }
    }

    public func flushPendingLogs() {
        let drained = logBuffer.drain()
        let batch = drained.lines
        if let status = drained.latestStatus, !status.isEmpty {
            setStatusText(status)
        }
        guard !batch.isEmpty else { return }
        var appended: [LogLine] = []
        appended.reserveCapacity(batch.count)
        for line in batch {
            nextLogID &+= 1
            appended.append(LogLine(id: nextLogID, text: line))
        }
        logLines.append(contentsOf: appended)
        if logLines.count > 400 {
            logLines.removeFirst(logLines.count - 400)
        }
    }

    public func clearLogs() {
        logBuffer.clear()
        logLines.removeAll()
    }

    public func refreshDevices(verbose: Bool = false) {
        guard operation == .idle else {
            if verbose {
                AppLogger.shared.debug("usb rescan deferred: operation \(operation.rawValue) active", category: "usb")
            }
            return
        }
        let eepromRoot = paths.eepromDir
        let prevSig = lastDeviceSig
        let prevPresence = presence
        let prevCheckedWarmKeys = checkedWarmKeys
        let transport = self.transport
        usbQueue.async { [weak self] in
            let devs: [DevInfo]
            do {
                devs = try transport.listDevices()
            } catch {
                AppLogger.shared.error("USBDevice.list() failed: \(error.localizedDescription)", category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("USB enumeration error: \(error.localizedDescription)")
                }
                return
            }

            let sig = devs.map { String(format: "%04x:%04x@%@:%u", $0.vid, $0.pid, $0.bus, $0.address) }.joined(separator: ",")
            let unchanged = (sig == prevSig)
            if unchanged && !verbose {
                if devs.isEmpty && prevPresence == .disconnected {
                    return
                }
                if let first = devs.first, first.isWarm,
                   case .warm(let prevBus, let prevAddr, _, _, _) = prevPresence,
                   prevBus == first.bus && prevAddr == first.address,
                   prevCheckedWarmKeys.contains("\(first.bus):\(first.address)") {
                    return
                }
            }

            Task { @MainActor [weak self] in
                guard let self, self.operation == .idle else { return }
                let changed = sig != self.lastDeviceSig
                self.lastDeviceSig = sig
                if changed || verbose {
                    if devs.isEmpty {
                        AppLogger.shared.info("usb enumerate: 0 Pakon devices", category: "usb")
                    } else {
                        AppLogger.shared.info("usb enumerate: \(devs.count) device(s) [\(sig)]", category: "usb")
                    }
                }
            }

            guard let first = devs.first else {
                Task { @MainActor [weak self] in
                    guard let self, self.operation == .idle else { return }
                    if self.presence != .disconnected {
                        self.presence = .disconnected
                        self.setStatusText("No Pakon scanner connected")
                    }
                    self.checkedWarmKeys.removeAll()
                }
                return
            }

            if first.isCold {
                Task { @MainActor [weak self] in
                    guard let self, self.operation == .idle else { return }
                    self.checkedWarmKeys.removeAll()
                    let next: ScannerPresence = .cold(bus: first.bus, address: first.address)
                    if self.presence != next {
                        self.presence = next
                        self.setStatusText("Bootloader detected — load firmware")
                    }
                }
                return
            }

            if first.isWarm {
                let key = "\(first.bus):\(first.address)"
                if unchanged,
                   case .warm(let prevBus, let prevAddr, _, _, _) = prevPresence,
                   prevBus == first.bus && prevAddr == first.address,
                   prevCheckedWarmKeys.contains(key) {
                    return
                }
                let dir = RollEnv.findEepromDir(eepromRoot: eepromRoot)
                let eep = dir.flatMap { SessionOps.loadEepromArchive($0) }
                Task { @MainActor [weak self] in
                    guard let self, self.operation == .idle else { return }
                    let model = eep?.scannerType == EepromLayout.typeF135 ? ScannerModel.f135 : (eep != nil ? .f135Plus : nil)
                    let prevForeign: Bool
                    if case .warm(let b, let a, _, _, let f) = self.presence, b == first.bus, a == first.address {
                        prevForeign = f
                    } else {
                        prevForeign = false
                    }
                    let next: ScannerPresence = .warm(
                        bus: first.bus,
                        address: first.address,
                        model: model,
                        serial: eep?.serial,
                        foreignFirmware: prevForeign
                    )
                    let wasWarm = self.presence.isWarm
                    if self.presence != next {
                        self.presence = next
                    }
                    if !wasWarm {
                        self.setStatusText("Ready")
                    }
                    if !self.checkedWarmKeys.contains(key) {
                        self.autoCheckAndArchiveWarmDevice(bus: first.bus, address: first.address)
                    }
                }
            }
        }
    }

    private func autoCheckAndArchiveWarmDevice(bus: String, address: UInt8) {
        guard operation == .idle else { return }
        operation = .readingEeprom
        let tracker = opTracker
        tracker.enter()
        let key = "\(bus):\(address)"
        let eepromRoot = paths.eepromDir
        let existingDir = RollEnv.findEepromDir(eepromRoot: eepromRoot)
        let transport = self.transport
        AppLogger.shared.info("warm probe + EEPROM check for \(key)", category: "usb")

        usbQueue.async { [weak self, tracker] in
            defer {
                tracker.leave()
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.operation = .idle
                }
            }
            let dev: ScannerLinkHandle
            do {
                dev = try transport.openWarm()
            } catch {
                AppLogger.shared.error("autoCheck openWarm failed: \(error.localizedDescription)", category: "usb")
                Task { @MainActor [weak self] in
                    self?.appendLog("Warm probe failed: \(error.localizedDescription)")
                    self?.flushPendingLogs()
                    self?.setStatusText("USB open failed: \(error.localizedDescription)")
                }
                return
            }
            defer { dev.close() }
            let link = dev.link
            let report = SessionOps.openCheck(link, timeoutMs: 2000) { msg in
                Task { @MainActor [weak self] in self?.appendLog(msg) }
            }
            Task { @MainActor [weak self] in
                self?.checkedWarmKeys.insert(key)
            }
            AppLogger.shared.info("openCheck model=\(report.model?.name ?? "nil") failures=\(report.failures)", category: "usb")
            let foreign = report.failures > 0 && report.model == nil
            if let existingDir = existingDir, let eep = SessionOps.loadEepromArchive(existingDir), eep.decodable {
                Task { @MainActor [weak self] in
                    self?.presence = .warm(
                        bus: bus,
                        address: address,
                        model: report.model ?? (eep.scannerType == EepromLayout.typeF135 ? .f135 : .f135Plus),
                        serial: eep.serial,
                        foreignFirmware: foreign
                    )
                }
                return
            }

            // Archive EEPROM on first sight using standard eeprom_0x52_<section>.bin filenames
            let sections = EEPROMReader.readSections(link, timeoutMs: 2000)
            if let err = sections.error {
                AppLogger.shared.warn("EEPROM read partial/error: \(err)", category: "usb")
                Task { @MainActor [weak self] in self?.appendLog("EEPROM read warning: \(err)") }
            }
            let decoded = EepromLayout.decode(sections.data.map { Optional($0.1) })
            if decoded.decodable {
                let tag = decoded.scannerType == EepromLayout.typeF135 ? "F135" : "F135plus"
                let stamp = Self.makeStampFormatter().string(from: Date())
                let dir = eepromRoot.appendingPathComponent("\(tag)-\(decoded.serial)-\(stamp)")
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    for (name, bytes) in sections.data {
                        try Data(bytes).write(to: dir.appendingPathComponent(EEPROMReader.filename(for: name)), options: .atomic)
                    }
                    AppLogger.shared.info("archived EEPROM \(tag) serial=\(decoded.serial) -> \(dir.lastPathComponent)", category: "usb")
                    Task { @MainActor [weak self] in
                        self?.reloadArchives()
                        self?.appendLog("Archived EEPROM to \(dir.lastPathComponent)")
                        self?.presence = .warm(
                            bus: bus,
                            address: address,
                            model: decoded.scannerType == EepromLayout.typeF135 ? .f135 : .f135Plus,
                            serial: decoded.serial,
                            foreignFirmware: foreign
                        )
                    }
                } catch {
                    AppLogger.shared.error("failed to archive EEPROM to \(dir.lastPathComponent): \(error.localizedDescription)", category: "usb")
                    Task { @MainActor [weak self] in
                        self?.appendLog("ERROR: failed to archive EEPROM: \(error.localizedDescription)")
                    }
                }
            } else {
                AppLogger.shared.warn("EEPROM not decodable: \(decoded.warnings.joined(separator: "; "))", category: "usb")
            }
        }
    }

    public func readEEPROM() {
        guard operation == .idle else { return }
        operation = .readingEeprom
        setStatusText("Reading scanner EEPROM...")
        let tracker = opTracker
        tracker.enter()
        let eepromRoot = paths.eepromDir
        let curPresence = presence
        let transport = self.transport
        AppLogger.shared.info("manual readEEPROM started", category: "usb")

        usbQueue.async { [weak self, tracker] in
            defer {
                tracker.leave()
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.operation = .idle
                }
            }
            do {
                let dev = try transport.openWarm()
                defer { dev.close() }
                let link = dev.link
                let sections = EEPROMReader.readSections(link, timeoutMs: 2000)
                if let err = sections.error {
                    AppLogger.shared.warn("readEEPROM section warning: \(err)", category: "usb")
                    self?.appendLog("EEPROM read warning: \(err)")
                }
                let decoded = EepromLayout.decode(sections.data.map { Optional($0.1) })
                guard decoded.decodable else {
                    let msg = decoded.warnings.joined(separator: "; ")
                    AppLogger.shared.error("readEEPROM undecodable: \(msg)", category: "usb")
                    Task { @MainActor [weak self] in
                        self?.setStatusText("EEPROM undecodable")
                        self?.appendLog("ERROR: EEPROM undecodable (\(msg))")
                        self?.flushPendingLogs()
                    }
                    return
                }
                let tag = decoded.scannerType == EepromLayout.typeF135 ? "F135" : "F135plus"
                let dir = eepromRoot.appendingPathComponent("\(tag)-\(decoded.serial)-\(Self.makeStampFormatter().string(from: Date()))")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for (name, bytes) in sections.data {
                    try Data(bytes).write(to: dir.appendingPathComponent(EEPROMReader.filename(for: name)), options: .atomic)
                }
                AppLogger.shared.info("readEEPROM archived \(tag) serial=\(decoded.serial) -> \(dir.lastPathComponent)", category: "usb")
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.reloadArchives()
                    self.appendLog("Read & archived EEPROM \(tag) #\(decoded.serial) -> \(dir.lastPathComponent)")
                    self.flushPendingLogs()
                    self.setStatusText("EEPROM archived (\(tag) #\(decoded.serial))")
                    if case .warm(let bus, let addr, _, _, let foreign) = self.presence {
                        self.presence = .warm(
                            bus: bus,
                            address: addr,
                            model: decoded.scannerType == EepromLayout.typeF135 ? .f135 : .f135Plus,
                            serial: decoded.serial,
                            foreignFirmware: foreign
                        )
                    } else if case .warm(let bus, let addr, _, _, let foreign) = curPresence {
                        self.presence = .warm(
                            bus: bus,
                            address: addr,
                            model: decoded.scannerType == EepromLayout.typeF135 ? .f135 : .f135Plus,
                            serial: decoded.serial,
                            foreignFirmware: foreign
                        )
                    }
                }
            } catch {
                AppLogger.shared.error("readEEPROM failed: \(error.localizedDescription)", category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("EEPROM read failed: \(error.localizedDescription)")
                    self?.appendLog("ERROR: \(error.localizedDescription)")
                    self?.flushPendingLogs()
                }
            }
        }
    }

    public func loadDefaultFirmware(pakfwURL: URL? = nil, hexPair: (URL, URL)? = nil) {
        guard operation == .idle else { return }
        operation = .firmware
        setStatusText("Loading firmware...")
        checkedWarmKeys.removeAll()
        let tracker = opTracker
        tracker.enter()

        let recordFirmware = onFirmwareLoadRecorded
        let transport = self.transport
        let usePakfw = pakfwURL
        let useHex = hexPair ?? (
            paths.firmwareURL("PknLdr.hex"),
            paths.firmwareURL("Pakon7.hex")
        )
        let t0 = Date()
        AppLogger.shared.info(
            usePakfw != nil ? "firmware load start pakfw=\(usePakfw!.path)" : "firmware load start hex=(\(useHex.0.lastPathComponent), \(useHex.1.lastPathComponent))",
            category: "usb"
        )

        usbQueue.async { [weak self, tracker] in
            defer {
                tracker.leave()
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.operation = .idle
                    self?.checkedWarmKeys.removeAll()
                    self?.refreshDevices(verbose: true)
                }
            }
            do {
                if let fw = usePakfw {
                    try transport.loadFirmwarePakfwFile(fw) { line in
                        self?.appendLog(line)
                    }
                    let sha = (try? Data(contentsOf: fw)).map(EEPROMReader.sha256Hex) ?? ""
                    recordFirmware?(FirmwareLoadRecord(source: fw.lastPathComponent, kind: "pakfw", sha256: sha))
                } else {
                    try transport.loadFirmwareHexFiles(stage1URL: useHex.0, mainURL: useHex.1) { line in
                        self?.appendLog(line)
                    }
                    let sha = (try? Data(contentsOf: useHex.1)).map(EEPROMReader.sha256Hex) ?? ""
                    recordFirmware?(FirmwareLoadRecord(source: "\(useHex.0.lastPathComponent)+\(useHex.1.lastPathComponent)", kind: "hex", sha256: sha))
                }
                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(String(format: "firmware load succeeded in %.2fs", dt), category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Firmware loaded — scanner ready")
                }
            } catch {
                AppLogger.shared.error("firmware load failed: \(error.localizedDescription)", category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Firmware load failed: \(error.localizedDescription)")
                    self?.appendLog("ERROR: \(error.localizedDescription)")
                    self?.flushPendingLogs()
                }
            }
        }
    }

    public func startScan(
        film: FilmKind,
        base: UInt32 = 16,
        ir: Bool,
        strips: Bool,
        recalibrate: Bool = false,
        ignoreLamp: Bool = false,
        rollNamePrefix: String? = nil,
        outputURL: URL? = nil,
        onComplete: ((URL) -> Void)? = nil
    ) {
        guard operation == .idle else { return }
        let effectiveBase: UInt32 = 16
        _ = base
        operation = .scanning
        stopFlag = AtomicFlag(false)
        scanSessionID &+= 1
        let sessionID = scanSessionID
        activeLivePump?.cancel()
        activeLivePump = nil
        livePreview.reset()
        telemetry.reset()
        playedWaitingCue = false
        setStatusText("Preparing scan...")
        let tracker = opTracker
        tracker.enter()

        let effectivePrefix = rollNamePrefix ?? scanRollPrefix
        let targetURL = outputURL ?? defaultRawDestination(film: film, base: effectiveBase, prefix: effectivePrefix)
        let eepromDir = RollEnv.findEepromDir(eepromRoot: paths.eepromDir)
        let resourceRoot = paths.resourceRoot
        let tap = LiveStrip.auto(isNegative: film.isNegative, grey: film.isGrey)
        let flag = self.stopFlag
        let transport = self.transport
        let t0 = Date()
        AppLogger.shared.info(
            "scan start film=\(film.name) base=\(effectiveBase) ir=\(ir) strips=\(strips) recalibrate=\(recalibrate) ignoreLamp=\(ignoreLamp) target=\(targetURL.path)",
            category: "scan"
        )

        let pump = LivePreviewPump(renderQueue: liveRenderQueue, minFrameIntervalNs: 16_000_000) { [weak self, weak tap] ack in
            guard let tap, let snap = tap.renderCGImage() else {
                ack(0)
                return
            }
            Task { @MainActor [weak self] in
                defer { ack(snap.seq) }
                guard let self,
                      self.scanSessionID == sessionID,
                      self.operation == .scanning else {
                    return
                }
                self.livePreview.update(image: snap.image, seq: snap.seq)
            }
        }
        self.activeLivePump = pump
        tap.setOnUpdate { [weak pump] seq in
            pump?.notify(seq: seq)
        }

        usbQueue.async { [weak self, tracker] in
            defer {
                tap.setOnUpdate(nil)
                pump.cancel()
                tracker.leave()
                Task { @MainActor [weak self] in
                    if self?.scanSessionID == sessionID {
                        self?.activeLivePump = nil
                        self?.telemetry.setScanPhase(.idle)
                    }
                    self?.flushPendingLogs()
                    self?.operation = .idle
                    self?.refreshCalibrationStatus(film: film, base: effectiveBase, ir: ir)
                }
            }
            guard let dir = eepromDir, let eep = SessionOps.loadEepromArchive(dir) else {
                AppLogger.shared.error("scan aborted: no EEPROM archive found in \(self?.paths.eepromDir.path ?? "")", category: "scan")
                Task { @MainActor [weak self] in
                    self?.setStatusText("No EEPROM archive found; click Read EEPROM or reconnect scanner")
                }
                return
            }
            tap.setNegMatrix(eep.negMatrix)
            let prodTable = ProdTable.read(url: ProdTable.path(repoRoot: resourceRoot))
            do {
                let dev = try transport.openWarm()
                defer { dev.close() }
                let link = dev.link
                let opt = ScanOptions(
                    base: effectiveBase,
                    ir: ir,
                    film: film,
                    recalibrate: recalibrate,
                    maxBytes: 0,
                    strips: strips,
                    ignoreLamp: ignoreLamp,
                    timeoutMs: 2000
                )
                try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let stats = try Scanner.scanCodeWithTap(
                    link,
                    eeprom: eep,
                    eepromDir: dir,
                    image: targetURL,
                    opt: opt,
                    stop: flag,
                    tap: tap,
                    telemetry: { t in
                        let nextPhase = Self.mapTelemetryPhase(t.phase)
                        let stripCount = (t.phase == .stripComplete) ? (t.stripIndex + 1) : t.stripIndex
                        let dxLabel: String? = t.dxFilm.map { (prod, gen) in
                            if let info = prodTable.lookup(product: Int32(prod), generation: Int32(gen)),
                               let name = info.name, !name.isEmpty {
                                return name
                            }
                            return "DX \(prod)/\(gen)"
                        }
                        let bytes = t.bytesWritten
                        let rows = t.rowsApprox
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.scanSessionID == sessionID,
                                  self.operation == .scanning else { return }
                            self.telemetry.applyProgress(
                                phase: nextPhase,
                                bytesWritten: bytes,
                                rowsApprox: rows,
                                stripCount: stripCount,
                                dxLabel: dxLabel
                            )
                            if nextPhase == .waitingForFilm && !self.playedWaitingCue {
                                self.playedWaitingCue = true
                                self.playCueIfEnabled("Tink")
                            }
                        }
                    }
                ) { line in
                    self?.appendLog(line)
                }
                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(
                    String(format: "scan finished in %.2fs written=%llu reads=%llu cmds=%llu errors=%llu strips=%d",
                           dt, stats.written, stats.reads, stats.cmds, stats.errors, stats.strips.count),
                    category: "scan"
                )
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.flushPendingLogs()
                    if self.scanSessionID == sessionID {
                        self.activeLivePump = nil
                        self.telemetry.setScanPhase(.idle)
                    }
                    self.operation = .idle
                    self.lastScanURL = targetURL
                    if stats.written > self.telemetry.scanBytesWritten {
                        self.telemetry.setScanBytesWritten(stats.written)
                    }
                    if stats.strips.count > self.telemetry.scanStripCount {
                        self.telemetry.setScanStripCount(stats.strips.count)
                    }
                    self.setStatusText("Scan complete (\(stats.written) bytes)")
                    self.playCueIfEnabled("Glass")
                    onComplete?(targetURL)
                }
            } catch {
                AppLogger.shared.error("scan failed: \(error.localizedDescription)", category: "scan")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Scan failed: \(error.localizedDescription)")
                    self?.appendLog("ERROR: \(error.localizedDescription)")
                    self?.flushPendingLogs()
                }
            }
        }
    }

    public func calibrate(film: FilmKind, base: UInt32 = 16, ir: Bool, ignoreLamp: Bool = false) {
        guard operation == .idle else { return }
        let effectiveBase: UInt32 = 16
        _ = base
        operation = .calibrating
        stopFlag = AtomicFlag(false)
        setStatusText("Calibrating (\(film.name), base \(effectiveBase)\(ir ? "+IR" : ""))...")
        let tracker = opTracker
        tracker.enter()

        let eepromDir = RollEnv.findEepromDir(eepromRoot: paths.eepromDir)
        let flag = self.stopFlag
        let transport = self.transport
        let t0 = Date()
        AppLogger.shared.info("calibration start film=\(film.name) base=\(effectiveBase) ir=\(ir) ignoreLamp=\(ignoreLamp)", category: "scan")

        usbQueue.async { [weak self, tracker] in
            defer {
                tracker.leave()
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.operation = .idle
                    self?.refreshCalibrationStatus(film: film, base: effectiveBase, ir: ir)
                }
            }
            guard let dir = eepromDir, let eep = SessionOps.loadEepromArchive(dir) else {
                AppLogger.shared.error("calibration aborted: no EEPROM archive found", category: "scan")
                Task { @MainActor [weak self] in
                    self?.setStatusText("No EEPROM archive found; click Read EEPROM first")
                }
                return
            }
            do {
                let dev = try transport.openWarm()
                defer { dev.close() }
                let link = dev.link
                let logOut: ScanOut = { msg in
                    self?.appendLog(msg)
                }
                let session = try SessionOps.setupSession(link, eeprom: eep, base: effectiveBase, ir: ir, timeoutMs: 2000, out: logOut)
                let td = TeardownGuard(link: link, st: session.st, timeoutMs: 2000)
                defer {
                    _ = try? td.finish()
                    SessionOps.panel(link, st: session.st, word: PakonConstants.panelIdle, timeoutMs: 2000, out: logOut)
                }
                try Calib.lampWaitWithStop(link, st: session.st, timeoutMs: 2000, ignoreFault: ignoreLamp, who: "calibrate", stop: flag, out: logOut)
                let cal = try Calib.scanCalibrateWithStop(link, session: session, timeoutMs: 2000, eepromDir: dir, film: film, force: true, stop: flag, out: logOut)
                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(
                    String(format: "calibration succeeded in %.2fs gains=%@ offsets=%@ cur=%@ duty=%@",
                           dt, "\(cal.gain)", "\(cal.off)", "\(cal.cur)", "\(cal.duty)"),
                    category: "scan"
                )
                Task { @MainActor [weak self] in
                    self?.appendLog("Calibration saved (\(film.name) base \(effectiveBase)\(ir ? "+IR" : ""))")
                    self?.flushPendingLogs()
                    self?.setStatusText("Calibration saved")
                }
            } catch {
                AppLogger.shared.error("calibration failed: \(error.localizedDescription)", category: "scan")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Calibration failed: \(error.localizedDescription)")
                    self?.appendLog("ERROR: \(error.localizedDescription)")
                    self?.flushPendingLogs()
                }
            }
        }
    }

    public func stopActiveOperation() {
        stopFlag.value = true
        setStatusText("Stopping scanner...")
        AppLogger.shared.warn("stop requested for operation \(operation.rawValue)", category: "usb")
    }

    public func ejectFilm() {
        guard operation == .idle else { return }
        operation = .ejecting
        stopFlag = AtomicFlag(false)
        setStatusText("Ejecting film...")
        let tracker = opTracker
        tracker.enter()

        let eepromDir = RollEnv.findEepromDir(eepromRoot: paths.eepromDir)
        let flag = self.stopFlag
        let transport = self.transport
        let t0 = Date()
        AppLogger.shared.info("ejectFilm start", category: "usb")
        usbQueue.async { [weak self, tracker] in
            defer {
                tracker.leave()
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.operation = .idle
                }
            }
            guard let dir = eepromDir, let eep = SessionOps.loadEepromArchive(dir) else {
                AppLogger.shared.error("ejectFilm aborted: no EEPROM archive", category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("No EEPROM archive available for eject")
                }
                return
            }
            do {
                let dev = try transport.openWarm()
                defer { dev.close() }
                let link = dev.link
                let end = try Transport.transport(link, eeprom: eep, eject: true, limitSeconds: 60.0, timeoutMs: 2000, stop: flag) { msg in
                    self?.appendLog(msg)
                }
                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(String(format: "ejectFilm finished in %.2fs: %@", dt, end.text), category: "usb")
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.setStatusText("Eject: \(end.text)")
                }
            } catch {
                AppLogger.shared.error("ejectFilm failed: \(error.localizedDescription)", category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Eject failed: \(error.localizedDescription)")
                    self?.appendLog("ERROR: \(error.localizedDescription)")
                    self?.flushPendingLogs()
                }
            }
        }
    }

    public func beginTeardownWait() -> DispatchGroup? {
        flushPendingLogs()
        guard opTracker.isActive || operation != .idle else { return nil }
        stopFlag.value = true
        return opTracker.group
    }

    public func waitForTeardownOnQuit(timeoutSeconds: TimeInterval = 120.0) {
        guard let group = beginTeardownWait() else { return }
        _ = group.wait(timeout: .now() + timeoutSeconds)
        flushPendingLogs()
    }

    public func applyMockState(
        presence: ScannerPresence,
        operation: ScannerOperationKind = .idle,
        statusText: String = "Ready",
        logs: [String] = [],
        liveImage: CGImage? = nil,
        eepromArchives: [URL]? = nil,
        scanPhase: ScanPhase = .idle,
        calibrationStatus: CalibrationCacheStatus? = nil,
        liveDxLabel: String? = nil,
        scanBytesWritten: UInt64 = 0,
        scanRowsApprox: Int = 0,
        scanStripCount: Int = 0
    ) {
        self.presence = presence
        self.operation = operation
        setStatusText(statusText)
        self.logBuffer.clear()
        self.logLines = logs.map { line in
            nextLogID &+= 1
            return LogLine(id: nextLogID, text: line)
        }
        self.livePreview.setMock(image: liveImage)
        if let eepromArchives {
            self.eepromArchives = eepromArchives
        }
        if let calibrationStatus {
            setCalibrationStatus(calibrationStatus)
        }
        self.telemetry.setMock(
            scanPhase: scanPhase,
            scanBytesWritten: scanBytesWritten,
            scanRowsApprox: scanRowsApprox,
            scanStripCount: scanStripCount,
            liveDxLabel: liveDxLabel
        )
    }

    nonisolated private static func mapTelemetryPhase(_ phase: ScanTelemetryPhase) -> ScanPhase {
        switch phase {
        case .warmingLamp: return .warmingLamp
        case .calibrating: return .calibrating
        case .waitingForFilm: return .waitingForFilm
        case .scanning: return .scanning
        case .stripComplete: return .stripReady
        case .ejecting: return .ejecting
        }
    }

    private func playCueIfEnabled(_ soundName: String) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              (audioCuesEnabledProvider?() ?? false) else {
            return
        }
        audioCuePlayer.playCue(named: soundName)
    }

    nonisolated public static func sanitizeRollPrefix(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingDash = false
        for scalar in raw.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar == "-" {
                if !out.isEmpty {
                    pendingDash = true
                }
            } else if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" {
                if pendingDash {
                    out.append("-")
                    pendingDash = false
                }
                out.append(scalar)
            }
        }
        return String(out)
    }

    nonisolated private static func buildRawDestination(
        workDir: URL,
        film: FilmKind,
        base: UInt32,
        prefix: String,
        date: Date
    ) -> URL {
        let effectiveBase: UInt32 = 16
        _ = base
        let clean = sanitizeRollPrefix(prefix)
        let prefixPart = clean.isEmpty ? "" : "\(clean)-"
        let name = "\(prefixPart)scan-\(film.name)-base\(effectiveBase)-\(makeStampFormatter().string(from: date)).raw"
        return workDir.appendingPathComponent(name)
    }

    public func previewNextRawDestination(
        workDir: URL,
        film: FilmKind? = nil,
        base: UInt32 = 16,
        prefix: String? = nil,
        date: Date = Date()
    ) -> URL {
        Self.buildRawDestination(
            workDir: workDir,
            film: film ?? scanFilm,
            base: base,
            prefix: prefix ?? scanRollPrefix,
            date: date
        )
    }

    private func defaultRawDestination(film: FilmKind, base: UInt32, prefix: String = "") -> URL {
        Self.buildRawDestination(
            workDir: workDirProvider?() ?? paths.defaultWorkDir,
            film: film,
            base: base,
            prefix: prefix,
            date: Date()
        )
    }
}
