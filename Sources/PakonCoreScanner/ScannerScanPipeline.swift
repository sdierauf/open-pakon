import Foundation
import CoreGraphics
import Combine
import PakonProto
import PakonUSB
import PakonScan
import PakonImageCore
import PakonImageLive
import PakonCoreBase


extension ScannerManager {
    public func startScan(
        film: FilmKind,
        base: UInt32 = 16,
        ir: Bool,
        strips: Bool,
        recalibrate: Bool = false,
        ignoreLamp: Bool = false,
        rollName: String? = nil,
        maxBytes: UInt64 = 4096 << 20,
        outputURL: URL? = nil,
        onComplete: ((URL) -> Void)? = nil
    ) {
        guard operation == .idle else { return }
        let effectiveBase: UInt32 = 16
        _ = base

        let trimmedRollName = (rollName ?? scanRollName).trimmingCharacters(in: .whitespacesAndNewlines)
        if outputURL == nil && !trimmedRollName.isEmpty {
            do {
                _ = try RollFolderNaming.validateScanRollName(trimmedRollName)
            } catch {
                let message = "Scan failed: \(error.localizedDescription)"
                AppLogger.shared.error("scan aborted: \(error.localizedDescription)", category: "scan")
                setStatusText(message)
                return
            }
        }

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

        let resolvedWorkDir = workDirProvider?() ?? paths.defaultWorkDir
        let scanDate = Date()
        let rawFilename = Self.rawFilename(film: film, base: effectiveBase, date: scanDate)
        let previewTargetURL = outputURL ?? previewNextRawDestination(
            workDir: resolvedWorkDir,
            film: film,
            base: effectiveBase,
            rollName: trimmedRollName,
            date: scanDate
        )
        self.activeScanURL = previewTargetURL
        let isWarmWithUnknownSerial = presence.isWarm && connectedWarmSerial == nil
        let warmSerial = connectedWarmSerial
        let eepromDir: URL? = isWarmWithUnknownSerial
            ? nil
            : RollEnv.findEepromDir(eepromRoot: paths.eepromDir, connectedSerial: warmSerial)
        let resourceRoot = paths.resourceRoot
        let tap = LiveStrip.auto(isNegative: film.isNegative, grey: film.isGrey)
        let flag = self.stopFlag
        let transport = self.transport
        let t0 = Date()
        AppLogger.shared.info(
            "scan start film=\(film.name) base=\(effectiveBase) ir=\(ir) strips=\(strips) recalibrate=\(recalibrate) ignoreLamp=\(ignoreLamp) rollName=\(trimmedRollName.isEmpty ? "<auto>" : trimmedRollName) previewTarget=\(previewTargetURL.path)",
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
            let activity = Self.beginHardwareActivity(reason: "Pakon film scan")
            defer { Self.endHardwareActivity(activity) }
            var sawNoDevice = false
            defer {
                let forceRefresh = sawNoDevice
                tap.setOnUpdate(nil)
                pump.cancel()
                tracker.leave()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.flushPendingLogs()
                    if self.scanSessionID == sessionID {
                        self.activeLivePump = nil
                        self.activeScanURL = nil
                        self.telemetry.setScanPhase(.idle)
                        self.operation = .idle
                        self.refreshCalibrationStatus(film: film, base: effectiveBase, ir: ir)
                        self.finishOperationAndRefreshIfNeeded(forceRefresh: forceRefresh)
                    } else if forceRefresh {
                        self.finishOperationAndRefreshIfNeeded(forceRefresh: true)
                    }
                }
            }
            guard let dir = eepromDir, let eep = SessionOps.loadEepromArchive(dir) else {
                let message: String
                if isWarmWithUnknownSerial {
                    message = "Scanner serial unknown; click Read EEPROM or reconnect scanner"
                } else if let serial = warmSerial {
                    message = "No EEPROM archive found for scanner #\(serial); click Read EEPROM or reconnect scanner"
                } else {
                    message = "No EEPROM archive found; click Read EEPROM or reconnect scanner"
                }
                AppLogger.shared.error("scan aborted: \(message) (dir=\(self?.paths.eepromDir.path ?? ""))", category: "scan")
                Task { @MainActor [weak self] in
                    self?.setStatusText(message)
                }
                return
            }
            tap.setNegMatrix(eep.negMatrix)
            let prodTable = ProdTable.read(url: ProdTable.path(repoRoot: resourceRoot))
            var recordedAction = false
            var allocatedRollDir: URL? = nil
            var allocatedTargetURL: URL? = nil
            var sawFilm = false
            var scanSucceeded = false
            defer {
                if !scanSucceeded, let dir = allocatedRollDir {
                    let fm = FileManager.default
                    if let target = allocatedTargetURL {
                        let attrs = try? fm.attributesOfItem(atPath: target.path)
                        let fileSize = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
                        let hasFilmBytes = sawFilm && fm.fileExists(atPath: target.path) && fileSize > 0
                        if !hasFilmBytes {
                            try? fm.removeItem(at: target)
                            let sidecarURL = URL(fileURLWithPath: target.path + ".json")
                            try? fm.removeItem(at: sidecarURL)
                            let sidecarTmpURL = URL(fileURLWithPath: target.path + ".json.tmp")
                            try? fm.removeItem(at: sidecarTmpURL)
                        }
                    }
                    if let entries = try? fm.contentsOfDirectory(atPath: dir.path), entries.isEmpty {
                        try? fm.removeItem(at: dir)
                    }
                }
            }
            do {
                let dev = try transport.openWarm()
                defer { dev.close() }
                let link = dev.link
                self?.setActiveLink(link)
                defer { self?.setActiveLink(nil) }

                let targetURL: URL
                if let explicit = outputURL {
                    try FileManager.default.createDirectory(at: explicit.deletingLastPathComponent(), withIntermediateDirectories: true)
                    targetURL = explicit
                } else {
                    let allocated = try RollFolderNaming.allocateScanRollDirectory(
                        in: resolvedWorkDir,
                        requestedName: trimmedRollName.isEmpty ? nil : trimmedRollName
                    )
                    allocatedRollDir = allocated.directory
                    targetURL = allocated.directory.appendingPathComponent(rawFilename)
                    allocatedTargetURL = targetURL
                    self?.appendLog("Roll folder: \(allocated.directory.lastPathComponent)")
                    if let collided = allocated.collidedFrom {
                        self?.appendLog("Roll folder '\(collided)' already exists; saving to '\(allocated.directory.lastPathComponent)'")
                    }
                    Task { @MainActor [weak self] in
                        guard let self, self.scanSessionID == sessionID, self.operation == .scanning else { return }
                        self.activeScanURL = targetURL
                    }
                }

                let opt = ScanOptions(
                    base: effectiveBase,
                    ir: ir,
                    film: film,
                    recalibrate: recalibrate,
                    maxBytes: maxBytes,
                    strips: strips,
                    ignoreLamp: ignoreLamp,
                    timeoutMs: 2000
                )
                transport.recordActionStarted(LinkSessionAction(
                    kind: "scan",
                    film: film.name,
                    base: effectiveBase,
                    ir: ir,
                    strips: strips,
                    recalibrate: recalibrate,
                    ignoreLamp: ignoreLamp,
                    maxBytes: maxBytes
                ))
                recordedAction = true
                let stats = try Scanner.scanCodeWithTap(
                    link,
                    eeprom: eep,
                    eepromDir: dir,
                    image: targetURL,
                    opt: opt,
                    stop: flag,
                    tap: tap,
                    telemetry: { t in
                        if t.phase == .scanning || t.phase == .stripComplete {
                            sawFilm = true
                        }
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
                scanSucceeded = true
                let dt = Date().timeIntervalSince(t0)
                let recordedSha = transport.isRecordingTrace ? EEPROMReader.sha256Hex(fileAt: targetURL) : nil
                transport.recordActionCompleted(succeeded: true, bytesWritten: stats.written, rawSha256: recordedSha)
                AppLogger.shared.info(
                    String(format: "scan finished in %.2fs written=%llu reads=%llu cmds=%llu errors=%llu strips=%d target=%@",
                           dt, stats.written, stats.reads, stats.cmds, stats.errors, stats.strips.count, targetURL.path),
                    category: "scan"
                )
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.flushPendingLogs()
                    if self.scanSessionID == sessionID {
                        self.activeLivePump = nil
                        self.telemetry.setScanPhase(.idle)
                        self.operation = .idle
                    }
                    if outputURL == nil,
                       !trimmedRollName.isEmpty,
                       self.scanRollName.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedRollName {
                        self.scanRollName = ""
                    }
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
            } catch ScanError.noDevice {
                if recordedAction {
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                }
                sawNoDevice = true
                AppLogger.shared.error("scan failed: no scanner", category: "scan")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Scan failed: \(ScanError.noDevice.localizedDescription)")
                    self?.appendLog("ERROR: \(ScanError.noDevice.localizedDescription)")
                    self?.flushPendingLogs()
                }
            } catch USBError.noDevice {
                if recordedAction {
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                }
                sawNoDevice = true
                AppLogger.shared.error("scan failed: no scanner", category: "scan")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Scan failed: \(USBError.noDevice.localizedDescription)")
                    self?.appendLog("ERROR: \(USBError.noDevice.localizedDescription)")
                    self?.flushPendingLogs()
                }
            } catch {
                if recordedAction {
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                }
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
        telemetry.setScanPhase(.calibrating)
        setStatusText("Calibrating (\(film.name), base \(effectiveBase)\(ir ? "+IR" : ""))…")
        let tracker = opTracker
        tracker.enter()

        let isWarmWithUnknownSerial = presence.isWarm && connectedWarmSerial == nil
        let warmSerial = connectedWarmSerial
        let eepromDir: URL? = isWarmWithUnknownSerial
            ? nil
            : RollEnv.findEepromDir(eepromRoot: paths.eepromDir, connectedSerial: warmSerial)
        let flag = self.stopFlag
        let transport = self.transport
        let t0 = Date()
        AppLogger.shared.info("calibration start film=\(film.name) base=\(effectiveBase) ir=\(ir) ignoreLamp=\(ignoreLamp)", category: "scan")

        usbQueue.async { [weak self, tracker] in
            let activity = Self.beginHardwareActivity(reason: "Pakon scanner calibration")
            defer { Self.endHardwareActivity(activity) }
            var sawNoDevice = false
            defer {
                let forceRefresh = sawNoDevice
                tracker.leave()
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.telemetry.setScanPhase(.idle)
                    self?.operation = .idle
                    self?.refreshCalibrationStatus(film: film, base: effectiveBase, ir: ir)
                    self?.finishOperationAndRefreshIfNeeded(forceRefresh: forceRefresh)
                }
            }
            guard let dir = eepromDir, let eep = SessionOps.loadEepromArchive(dir) else {
                let message: String
                if isWarmWithUnknownSerial {
                    message = "Scanner serial unknown; click Read EEPROM or reconnect scanner"
                } else if let serial = warmSerial {
                    message = "No EEPROM archive found for scanner #\(serial); click Read EEPROM or reconnect scanner"
                } else {
                    message = "No EEPROM archive found; click Read EEPROM first"
                }
                AppLogger.shared.error("calibration aborted: \(message)", category: "scan")
                Task { @MainActor [weak self] in
                    self?.setStatusText(message)
                }
                return
            }
            var recordedAction = false
            do {
                let dev = try transport.openWarm()
                defer { dev.close() }
                let link = dev.link
                self?.setActiveLink(link)
                defer { self?.setActiveLink(nil) }
                transport.recordActionStarted(LinkSessionAction(
                    kind: "calibrate",
                    film: film.name,
                    base: effectiveBase,
                    ir: ir,
                    ignoreLamp: ignoreLamp
                ))
                recordedAction = true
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
                transport.recordActionCompleted(succeeded: true, bytesWritten: nil, rawSha256: nil)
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
            } catch ScanError.noDevice {
                if recordedAction {
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                }
                sawNoDevice = true
                AppLogger.shared.error("calibration failed: no scanner", category: "scan")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Calibration failed: \(ScanError.noDevice.localizedDescription)")
                    self?.appendLog("ERROR: \(ScanError.noDevice.localizedDescription)")
                    self?.flushPendingLogs()
                }
            } catch USBError.noDevice {
                if recordedAction {
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                }
                sawNoDevice = true
                AppLogger.shared.error("calibration failed: no scanner", category: "scan")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Calibration failed: \(USBError.noDevice.localizedDescription)")
                    self?.appendLog("ERROR: \(USBError.noDevice.localizedDescription)")
                    self?.flushPendingLogs()
                }
            } catch {
                if recordedAction {
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                }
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
        abortActiveImageStream()
        setStatusText("Stopping scanner...")
        AppLogger.shared.warn("stop requested for operation \(operation.rawValue)", category: "usb")
    }

    public func ejectFilm() {
        guard operation == .idle else { return }
        operation = .ejecting
        stopFlag = AtomicFlag(false)
        telemetry.setScanPhase(.ejecting)
        setStatusText("Ejecting film…")
        let tracker = opTracker
        tracker.enter()

        let isWarmWithUnknownSerial = presence.isWarm && connectedWarmSerial == nil
        let warmSerial = connectedWarmSerial
        let eepromDir: URL? = isWarmWithUnknownSerial
            ? nil
            : RollEnv.findEepromDir(eepromRoot: paths.eepromDir, connectedSerial: warmSerial)
        let flag = self.stopFlag
        let transport = self.transport
        let t0 = Date()
        AppLogger.shared.info("ejectFilm start", category: "usb")
        usbQueue.async { [weak self, tracker] in
            let activity = Self.beginHardwareActivity(reason: "Pakon film eject")
            defer { Self.endHardwareActivity(activity) }
            var sawNoDevice = false
            defer {
                let forceRefresh = sawNoDevice
                tracker.leave()
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.telemetry.setScanPhase(.idle)
                    self?.operation = .idle
                    self?.finishOperationAndRefreshIfNeeded(forceRefresh: forceRefresh)
                }
            }
            guard let dir = eepromDir, let eep = SessionOps.loadEepromArchive(dir) else {
                let message: String
                if isWarmWithUnknownSerial {
                    message = "Scanner serial unknown; click Read EEPROM or reconnect scanner"
                } else if let serial = warmSerial {
                    message = "No EEPROM archive found for scanner #\(serial); click Read EEPROM or reconnect scanner"
                } else {
                    message = "No EEPROM archive available for eject"
                }
                AppLogger.shared.error("ejectFilm aborted: \(message)", category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText(message)
                }
                return
            }
            var recordedAction = false
            do {
                let dev = try transport.openWarm()
                defer { dev.close() }
                let link = dev.link
                self?.setActiveLink(link)
                defer { self?.setActiveLink(nil) }
                transport.recordActionStarted(LinkSessionAction(kind: "eject"))
                recordedAction = true
                let end = try Transport.transport(link, eeprom: eep, eject: true, limitSeconds: 60.0, timeoutMs: 2000, stop: flag) { msg in
                    self?.appendLog(msg)
                }
                let dt = Date().timeIntervalSince(t0)
                transport.recordActionCompleted(succeeded: true, bytesWritten: nil, rawSha256: nil)
                AppLogger.shared.info(String(format: "ejectFilm finished in %.2fs: %@", dt, end.text), category: "usb")
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.setStatusText("Eject: \(end.text)")
                }
            } catch ScanError.noDevice {
                if recordedAction {
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                }
                sawNoDevice = true
                AppLogger.shared.error("ejectFilm failed: no scanner", category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Eject failed: \(ScanError.noDevice.localizedDescription)")
                    self?.appendLog("ERROR: \(ScanError.noDevice.localizedDescription)")
                    self?.flushPendingLogs()
                }
            } catch USBError.noDevice {
                if recordedAction {
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                }
                sawNoDevice = true
                AppLogger.shared.error("ejectFilm failed: no scanner", category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Eject failed: \(USBError.noDevice.localizedDescription)")
                    self?.appendLog("ERROR: \(USBError.noDevice.localizedDescription)")
                    self?.flushPendingLogs()
                }
            } catch {
                if recordedAction {
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                }
                AppLogger.shared.error("ejectFilm failed: \(error.localizedDescription)", category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Eject failed: \(error.localizedDescription)")
                    self?.appendLog("ERROR: \(error.localizedDescription)")
                    self?.flushPendingLogs()
                }
            }
        }
    }


}
