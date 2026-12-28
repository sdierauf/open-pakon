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

public struct ScanDestinationPreview: Equatable, Sendable {
    public let nextSequentialNumber: String
    public let folderURL: URL?
    public let rawURL: URL?
    public let folderName: String
    public let collidedFrom: String?
    public let validationError: String?

    public init(
        nextSequentialNumber: String,
        folderURL: URL?,
        rawURL: URL?,
        folderName: String,
        collidedFrom: String? = nil,
        validationError: String? = nil
    ) {
        self.nextSequentialNumber = nextSequentialNumber
        self.folderURL = folderURL
        self.rawURL = rawURL
        self.folderName = folderName
        self.collidedFrom = collidedFrom
        self.validationError = validationError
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
    @Published public internal(set) var presence: ScannerPresence = .disconnected
    @Published public internal(set) var operation: ScannerOperationKind = .idle
    @Published public internal(set) var logLines: [LogLine] = []
    @Published public internal(set) var statusText: String = "Scanner not connected"
    @Published public internal(set) var activeScanURL: URL?
    @Published public internal(set) var lastScanURL: URL?
    @Published public internal(set) var eepromArchives: [URL] = []
    @Published public internal(set) var calibrationStatus: CalibrationCacheStatus = .unavailable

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
                if scanFilm == .bw && scanIr {
                    scanIr = false
                } else if scanFilm == .bwc41 && !scanIr {
                    scanIr = true
                } else {
                    refreshCalibrationStatus()
                }
            }
        }
    }
    @Published public var scanIr: Bool = true {
        didSet {
            if scanFilm == .bw && scanIr {
                scanIr = false
                return
            }
            if scanFilm == .bwc41 && !scanIr {
                scanFilm = .bw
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
    @Published public var scanRollName: String = ""

    public let livePreview = LivePreviewState()
    public var liveImage: CGImage? { livePreview.image }
    public var liveSeq: UInt64 { livePreview.seq }

    public let paths: AppPaths
    public let transport: ScannerTransport
    let audioCuePlayer: AudioCuePlaying
    let audioCuesEnabledProvider: (@MainActor () -> Bool)?
    let workDirProvider: (@MainActor () -> URL)?
    let onFirmwareLoadRecorded: (@Sendable (FirmwareLoadRecord) -> Void)?

    let usbQueue = DispatchQueue(label: "pakon.usb.ops", qos: .userInitiated)
    let liveRenderQueue = DispatchQueue(label: "pakon.live.render", qos: .userInitiated)
    private var hotplug: AnyObject?
    private var pollTimer: Timer?
    var stopFlag = AtomicFlag(false)
    var checkedWarmKeys: Set<String> = []
    var scanSessionID: UInt64 = 0
    var activeLivePump: LivePreviewPump?
    private var nextLogID: UInt64 = 0
    private var lastDeviceSig: String = "<uninitialized>"
    var playedWaitingCue = false
    final class OpTracker: @unchecked Sendable {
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

    private final class ActiveLinkBox: @unchecked Sendable {
        private let lock = NSLock()
        private var link: PakonLink?

        func set(_ next: PakonLink?) {
            lock.lock()
            link = next
            lock.unlock()
        }

        func abortStream() {
            lock.lock()
            let current = link
            lock.unlock()
            current?.abortImageStream()
        }
    }

    let opTracker = OpTracker()
    private let activeLinkBox = ActiveLinkBox()
    private let logBuffer = PendingLogBuffer()

    nonisolated internal func setActiveLink(_ link: PakonLink?) {
        activeLinkBox.set(link)
    }

    nonisolated internal func abortActiveImageStream() {
        activeLinkBox.abortStream()
    }

    nonisolated static func beginHardwareActivity(reason: String) -> NSObjectProtocol {
        ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .automaticTerminationDisabled, .suddenTerminationDisabled],
            reason: reason
        )
    }

    nonisolated static func endHardwareActivity(_ token: NSObjectProtocol) {
        ProcessInfo.processInfo.endActivity(token)
    }

    nonisolated static func makeStampFormatter() -> DateFormatter {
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
        onFirmwareLoadRecorded: (@Sendable (FirmwareLoadRecord) -> Void)? = nil,
        loadArchivesSynchronously: Bool = true
    ) {
        self.paths = paths
        self.transport = transport
        self.audioCuePlayer = audioCuePlayer
        self.audioCuesEnabledProvider = audioCuesEnabledProvider
        self.workDirProvider = workDirProvider
        self.onFirmwareLoadRecorded = onFirmwareLoadRecorded
        self.scanFilm = initialFilm
        self.scanIr = (initialFilm == .bw) ? false : ((initialFilm == .bwc41) ? true : initialIr)
        if loadArchivesSynchronously {
            reloadArchives()
        } else {
            reloadArchivesAsync()
        }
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
        archiveReloadGen &+= 1
        eepromArchives = RollEnv.archives(in: paths.eepromDir)
        refreshCalibrationStatus()
    }

    public func reloadArchivesAsync() {
        archiveReloadGen &+= 1
        let gen = archiveReloadGen
        let eepromDir = paths.eepromDir
        let film = scanFilm
        let ir = scanIr
        let connectedSerial = connectedWarmSerial
        let isWarmWithoutSerial = presence.isWarm && connectedSerial == nil
        usbQueue.async { [weak self] in
            let archives = RollEnv.archives(in: eepromDir)
            let calStatus = Self.computeCalibrationStatus(
                eepromRoot: eepromDir,
                connectedSerial: connectedSerial,
                isWarmWithoutSerial: isWarmWithoutSerial,
                film: film,
                ir: ir
            )
            Task { @MainActor [weak self] in
                guard let self, self.archiveReloadGen == gen else { return }
                if self.eepromArchives != archives {
                    self.eepromArchives = archives
                }
                let currentWarmWithoutSerial = self.presence.isWarm && self.connectedWarmSerial == nil
                if currentWarmWithoutSerial == isWarmWithoutSerial
                    && self.scanFilm == film
                    && self.scanIr == ir
                    && self.connectedWarmSerial == connectedSerial {
                    self.setCalibrationStatus(calStatus)
                } else {
                    self.refreshCalibrationStatus()
                }
            }
        }
    }

    func setStatusText(_ text: String) {
        if statusText != text {
            statusText = text
        }
    }

    func setCalibrationStatus(_ next: CalibrationCacheStatus) {
        if calibrationStatus != next {
            calibrationStatus = next
        }
    }

    public var connectedWarmSerial: UInt64? {
        if case .warm(_, _, _, let serial?, _) = presence {
            return UInt64(serial)
        }
        return nil
    }

    nonisolated private static func computeCalibrationStatus(
        eepromRoot: URL,
        connectedSerial: UInt64?,
        isWarmWithoutSerial: Bool,
        film: FilmKind,
        ir: Bool
    ) -> CalibrationCacheStatus {
        let effectiveBase: UInt32 = 16
        if isWarmWithoutSerial {
            return .unavailable
        }
        guard let dir = RollEnv.findEepromDir(eepromRoot: eepromRoot, connectedSerial: connectedSerial),
              let eep = SessionOps.loadEepromArchive(dir) else {
            return .unavailable
        }
        guard let url = CalCache.path(dir: dir, film: film, base: effectiveBase, ir: ir),
              let rec = CalCache.load(
                  from: url,
                  serial: eep.serial,
                  offset: UInt32(eep.base(.b16).offset),
                  film: film,
                  linePx: 0
              ) else {
            return .missing
        }
        let now = Int64(Date().timeIntervalSince1970)
        let action = CalCache.needed(now: now, when: rec.when, whenFull: rec.whenFull)
        let ageMinutes = max(0, Int((now - rec.when) / 60))
        switch action {
        case .reuse:
            return .cached(ageMinutes: ageMinutes, refreshDue: false)
        case .refresh:
            return .cached(ageMinutes: ageMinutes, refreshDue: true)
        case .full:
            return .missing
        }
    }

    public func refreshCalibrationStatus(film: FilmKind? = nil, base: UInt32 = 16, ir: Bool? = nil) {
        _ = base
        let status = Self.computeCalibrationStatus(
            eepromRoot: paths.eepromDir,
            connectedSerial: connectedWarmSerial,
            isWarmWithoutSerial: presence.isWarm && connectedWarmSerial == nil,
            film: film ?? scanFilm,
            ir: ir ?? scanIr
        )
        setCalibrationStatus(status)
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

    private var refreshGen: UInt64 = 0
    private var archiveReloadGen: UInt64 = 0
    var pendingDeviceRefresh = false

    func finishOperationAndRefreshIfNeeded(forceRefresh: Bool = false) {
        let shouldRefresh = pendingDeviceRefresh || forceRefresh
        if shouldRefresh {
            pendingDeviceRefresh = false
            refreshDevices(verbose: false)
        }
    }

    nonisolated static func selectPrimaryDevice(from devs: [DevInfo]) -> DevInfo? {
        if let warm = devs.first(where: { $0.isWarm }) {
            return warm
        }
        if let cold = devs.first(where: { $0.isCold }) {
            return cold
        }
        return devs.first
    }

    nonisolated static func unsupportedScannerStatus(for dev: DevInfo) -> String {
        switch dev.pid {
        case 0x35F2:
            return "Unsupported Pakon scanner detected (F-235, PID 0x35F2)"
        case 0xF335:
            return "Unsupported Pakon scanner detected (F-335, PID 0xF335)"
        default:
            return String(format: "Unsupported Pakon scanner detected (PID 0x%04X)", dev.pid)
        }
    }

    public func refreshDevices(verbose: Bool = false) {
        guard operation == .idle else {
            pendingDeviceRefresh = true
            if verbose {
                AppLogger.shared.debug("usb rescan deferred: operation \(operation.rawValue) active", category: "usb")
            }
            return
        }
        refreshGen &+= 1
        let gen = refreshGen
        let eepromRoot = paths.eepromDir
        let prevPresence = self.presence
        let transport = self.transport
        usbQueue.async { [weak self] in
            let devs: [DevInfo]
            do {
                devs = try transport.listDevices()
            } catch {
                AppLogger.shared.error("USBDevice.list() failed: \(error.localizedDescription)", category: "usb")
                Task { @MainActor [weak self] in
                    guard let self, self.refreshGen == gen, self.operation == .idle else { return }
                    self.setStatusText("USB enumeration error: \(error.localizedDescription)")
                }
                return
            }

            let selected = Self.selectPrimaryDevice(from: devs)
            let sig = devs.map { String(format: "%04x:%04x@%@:%u", $0.vid, $0.pid, $0.bus, $0.address) }.joined(separator: ",")
            let eepInfo: (dir: URL?, eep: Eeprom?) = {
                guard let first = selected, first.isWarm else { return (nil, nil) }
                if case .warm(let prevBus, let prevAddr, _, let prevSerial?, _) = prevPresence,
                   prevBus == first.bus && prevAddr == first.address {
                    let dir = RollEnv.findEepromDir(eepromRoot: eepromRoot, connectedSerial: UInt64(prevSerial))
                    return (dir, dir.flatMap { SessionOps.loadEepromArchive($0) })
                }
                return (nil, nil)
            }()

            Task { @MainActor [weak self] in
                guard let self, self.refreshGen == gen, self.operation == .idle else { return }
                let unchanged = (sig == self.lastDeviceSig)
                if unchanged && !verbose {
                    if devs.isEmpty && self.presence == .disconnected {
                        return
                    }
                    if let first = selected, first.isWarm,
                       case .warm(let prevBus, let prevAddr, _, _, _) = self.presence,
                       prevBus == first.bus && prevAddr == first.address,
                       self.checkedWarmKeys.contains("\(first.bus):\(first.address)") {
                        return
                    }
                    if let first = selected, !first.isWarm && !first.isCold, self.presence == .disconnected {
                        return
                    }
                }

                let changed = !unchanged
                self.lastDeviceSig = sig
                if changed || verbose {
                    if devs.isEmpty {
                        AppLogger.shared.info("usb enumerate: 0 Pakon devices", category: "usb")
                    } else {
                        AppLogger.shared.info("usb enumerate: \(devs.count) device(s) [\(sig)]", category: "usb")
                        if devs.count > 1, let first = selected {
                            let picked = String(format: "%04x:%04x@%@:%u", first.vid, first.pid, first.bus, first.address)
                            AppLogger.shared.warn("multiple Pakon USB devices connected (\(devs.count)); selecting \(picked)", category: "usb")
                        }
                    }
                }

                guard let first = selected else {
                    if self.presence != .disconnected {
                        self.presence = .disconnected
                        self.setStatusText("No Pakon scanner connected")
                    }
                    self.checkedWarmKeys.removeAll()
                    return
                }

                if first.isCold {
                    self.checkedWarmKeys.removeAll()
                    let next: ScannerPresence = .cold(bus: first.bus, address: first.address)
                    if self.presence != next {
                        self.presence = next
                        self.setStatusText("Bootloader detected — load firmware")
                    }
                    return
                }

                if first.isWarm {
                    let key = "\(first.bus):\(first.address)"
                    if unchanged,
                       case .warm(let prevBus, let prevAddr, _, _, _) = self.presence,
                       prevBus == first.bus && prevAddr == first.address,
                       self.checkedWarmKeys.contains(key) {
                        return
                    }
                    let eep = eepInfo.eep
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
                    return
                }

                // Unsupported Pakon PID (e.g. F-235 0x35F2, F-335 0xF335, or other unknown variant).
                self.checkedWarmKeys.removeAll()
                let msg = Self.unsupportedScannerStatus(for: first)
                if self.presence != .disconnected {
                    self.presence = .disconnected
                }
                self.setStatusText(msg)
                if changed || verbose {
                    AppLogger.shared.warn(msg, category: "usb")
                }
            }
        }
    }


    public func beginTeardownWait() -> DispatchGroup? {
        flushPendingLogs()
        guard opTracker.isActive || operation != .idle else { return nil }
        stopFlag.value = true
        abortActiveImageStream()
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

    nonisolated static func mapTelemetryPhase(_ phase: ScanTelemetryPhase) -> ScanPhase {
        switch phase {
        case .warmingLamp: return .warmingLamp
        case .calibrating: return .calibrating
        case .waitingForFilm: return .waitingForFilm
        case .scanning: return .scanning
        case .stripComplete: return .stripReady
        case .ejecting: return .ejecting
        }
    }

    func playCueIfEnabled(_ soundName: String) {
        guard audioCuesEnabledProvider?() ?? false else {
            return
        }
        audioCuePlayer.playCue(named: soundName)
    }

    nonisolated public static func rawFilename(
        film: FilmKind,
        base: UInt32 = 16,
        date: Date = Date()
    ) -> String {
        let effectiveBase: UInt32 = 16
        _ = base
        return "scan-\(film.name)-base\(effectiveBase)-\(makeStampFormatter().string(from: date)).raw"
    }

    nonisolated public static func computeNextScanDestinationPreview(
        workDir: URL,
        film: FilmKind,
        base: UInt32 = 16,
        rollName: String,
        date: Date = Date()
    ) -> ScanDestinationPreview {
        let folderPreview = RollFolderNaming.previewScanRollFolder(
            in: workDir,
            requestedName: rollName
        )
        let filename = rawFilename(film: film, base: base, date: date)
        return ScanDestinationPreview(
            nextSequentialNumber: folderPreview.nextSequentialNumber,
            folderURL: folderPreview.folderURL,
            rawURL: folderPreview.folderURL?.appendingPathComponent(filename),
            folderName: folderPreview.folderName,
            collidedFrom: folderPreview.collidedFrom,
            validationError: folderPreview.validationError
        )
    }

    public func previewNextScanDestination(
        workDir: URL,
        film: FilmKind? = nil,
        base: UInt32 = 16,
        rollName: String? = nil,
        date: Date = Date()
    ) -> ScanDestinationPreview {
        Self.computeNextScanDestinationPreview(
            workDir: workDir,
            film: film ?? scanFilm,
            base: base,
            rollName: rollName ?? scanRollName,
            date: date
        )
    }

    public func previewNextRawDestination(
        workDir: URL,
        film: FilmKind? = nil,
        base: UInt32 = 16,
        rollName: String? = nil,
        date: Date = Date()
    ) -> URL {
        let preview = previewNextScanDestination(
            workDir: workDir,
            film: film,
            base: base,
            rollName: rollName,
            date: date
        )
        if let rawURL = preview.rawURL {
            return rawURL
        }
        return workDir
            .appendingPathComponent(preview.nextSequentialNumber)
            .appendingPathComponent(Self.rawFilename(film: film ?? scanFilm, base: base, date: date))
    }
}
