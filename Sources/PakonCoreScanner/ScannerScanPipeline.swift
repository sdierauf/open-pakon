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
    private enum ScanOutcome: Sendable {
        case aborted(String)
        case succeeded(url: URL, written: UInt64, stripCount: Int)
        case failed(String)
    }

    private enum SimpleOpOutcome: Sendable {
        case aborted(String)
        case succeeded(status: String, log: String?)
        case failed(prefix: String, message: String)
    }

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
        let effectiveBase: ScanBase = .b16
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

        let resolvedWorkDir = workDirProvider?() ?? paths.defaultWorkDir
        let scanDate = Date()
        let rawFilename = Self.rawFilename(film: film, base: effectiveBase.rawValue, date: scanDate)
        let previewTargetURL = outputURL ?? previewNextRawDestination(
            workDir: resolvedWorkDir,
            film: film,
            base: effectiveBase.rawValue,
            rollName: trimmedRollName,
            date: scanDate
        )
        let eepromLookup = snapshotEepromLookup()
        let resourceRoot = paths.resourceRoot
        let tap = LiveStrip.auto(isNegative: film.isNegative, grey: film.isGrey)
        let t0 = Date()
        AppLogger.shared.info(
            "scan start film=\(film.name) base=\(effectiveBase.rawValue) ir=\(ir) strips=\(strips) recalibrate=\(recalibrate) ignoreLamp=\(ignoreLamp) rollName=\(trimmedRollName.isEmpty ? "<auto>" : trimmedRollName) previewTarget=\(previewTargetURL.path)",
            category: "scan"
        )

        scanSessionID &+= 1
        let sessionID = scanSessionID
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

        runHardwareOperation(
            HardwareOperationSpec(
                kind: .scanning,
                initialStatus: "Preparing scan...",
                resetStopFlag: true,
                activityReason: "Pakon film scan"
            ),
            prepare: { [pump] in
                self.activeLivePump?.cancel()
                self.activeLivePump = pump
                self.livePreview.reset()
                self.telemetry.reset()
                self.playedWaitingCue = false
                self.activeScanURL = previewTargetURL
                tap.setOnUpdate { [weak pump] seq in
                    pump?.notify(seq: seq)
                }
            },
            work: { [weak self] context -> (ScanOutcome, Bool) in
                defer {
                    tap.setOnUpdate(nil)
                    pump.cancel()
                }
                let resolved: ResolvedEepromArchive
                switch eepromLookup.loadArchive(fallbackMessage: "No EEPROM archive found; click Read EEPROM or reconnect scanner") {
                case .found(let archive):
                    resolved = archive
                case .missing(let message):
                    AppLogger.shared.error("scan aborted: \(message) (dir=\(eepromLookup.eepromRootPath))", category: "scan")
                    return (.aborted(message), false)
                }

                tap.setNegMatrix(resolved.eeprom.negMatrix)
                let prodTable = ProdTable.read(url: ProdTable.path(repoRoot: resourceRoot))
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
                                try? fm.removeItem(at: URL(fileURLWithPath: target.path + ".json"))
                                try? fm.removeItem(at: URL(fileURLWithPath: target.path + ".json.tmp"))
                            }
                        }
                        if let entries = try? fm.contentsOfDirectory(atPath: dir.path), entries.isEmpty {
                            try? fm.removeItem(at: dir)
                        }
                    }
                }

                do {
                    let action = LinkSessionAction(
                        kind: "scan",
                        film: film.name,
                        base: effectiveBase.rawValue,
                        ir: ir,
                        strips: strips,
                        recalibrate: recalibrate,
                        ignoreLamp: ignoreLamp,
                        maxBytes: maxBytes
                    )
                    let (targetURL, stats): (URL, LoopStats) = try context.withWarmLink(action: action) { link in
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
                            context.appendLog("Roll folder: \(allocated.directory.lastPathComponent)")
                            if let collided = allocated.collidedFrom {
                                context.appendLog("Roll folder '\(collided)' already exists; saving to '\(allocated.directory.lastPathComponent)'")
                            }
                            Task { @MainActor [weak self] in
                                guard let self, self.scanSessionID == sessionID, self.operation == .scanning else { return }
                                self.activeScanURL = targetURL
                            }
                        }

                        let opt = ScanOptions(
                            base: effectiveBase.rawValue,
                            ir: ir,
                            film: film,
                            recalibrate: recalibrate,
                            maxBytes: maxBytes,
                            strips: strips,
                            ignoreLamp: ignoreLamp,
                            timeoutMs: 2000
                        )
                        let stats = try Scanner.scanCodeWithTap(
                            link,
                            eeprom: resolved.eeprom,
                            eepromDir: resolved.directory,
                            image: targetURL,
                            opt: opt,
                            stop: context.stopFlag,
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
                            context.appendLog(line)
                        }
                        scanSucceeded = true
                        let recordedSha = context.transport.isRecordingTrace ? EEPROMReader.sha256Hex(fileAt: targetURL) : nil
                        return ((targetURL, stats), stats.written, recordedSha)
                    }
                    let dt = Date().timeIntervalSince(t0)
                    AppLogger.shared.info(
                        String(format: "scan finished in %.2fs written=%llu reads=%llu cmds=%llu errors=%llu strips=%d target=%@",
                               dt, stats.written, stats.reads, stats.cmds, stats.errors, stats.strips.count, targetURL.path),
                        category: "scan"
                    )
                    return (.succeeded(url: targetURL, written: stats.written, stripCount: stats.strips.count), false)
                } catch {
                    let sawNoDevice = ScanError.isNoDevice(error)
                    AppLogger.shared.error("scan failed: \(sawNoDevice ? "no scanner" : error.localizedDescription)", category: "scan")
                    return (.failed(error.localizedDescription), sawNoDevice)
                }
            },
            onFinish: { manager, outcome, sawNoDevice in
                manager.flushPendingLogs()
                let isCurrentSession = (manager.scanSessionID == sessionID)
                if isCurrentSession {
                    manager.activeLivePump = nil
                    manager.activeScanURL = nil
                    manager.telemetry.setScanPhase(.idle)
                    manager.operation = .idle
                }
                switch outcome {
                case .aborted(let message):
                    manager.setStatusText(message)
                case .succeeded(let targetURL, let written, let stripCount):
                    if outputURL == nil,
                       !trimmedRollName.isEmpty,
                       manager.scanRollName.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedRollName {
                        manager.scanRollName = ""
                    }
                    manager.lastScanURL = targetURL
                    if written > manager.telemetry.scanBytesWritten {
                        manager.telemetry.setScanBytesWritten(written)
                    }
                    if stripCount > manager.telemetry.scanStripCount {
                        manager.telemetry.setScanStripCount(stripCount)
                    }
                    manager.setStatusText("Scan complete (\(written) bytes)")
                    manager.playCueIfEnabled("Glass")
                    onComplete?(targetURL)
                case .failed(let message):
                    manager.reportHardwareFailure(prefix: "Scan failed", errorDescription: message)
                }
                if isCurrentSession {
                    manager.refreshCalibrationStatus(film: film, base: effectiveBase.rawValue, ir: ir)
                    manager.finishOperationAndRefreshIfNeeded(forceRefresh: sawNoDevice)
                } else if sawNoDevice {
                    manager.finishOperationAndRefreshIfNeeded(forceRefresh: true)
                }
            }
        )
    }

    public func calibrate(film: FilmKind, base: UInt32 = 16, ir: Bool, ignoreLamp: Bool = false) {
        guard operation == .idle else { return }
        let effectiveBase: ScanBase = .b16
        _ = base
        let eepromLookup = snapshotEepromLookup()
        let t0 = Date()
        AppLogger.shared.info("calibration start film=\(film.name) base=\(effectiveBase.rawValue) ir=\(ir) ignoreLamp=\(ignoreLamp)", category: "scan")

        runHardwareOperation(
            HardwareOperationSpec(
                kind: .calibrating,
                initialStatus: "Calibrating (\(film.name), base \(effectiveBase.rawValue)\(ir ? "+IR" : ""))…",
                initialScanPhase: .calibrating,
                resetStopFlag: true,
                activityReason: "Pakon scanner calibration"
            ),
            work: { context -> (SimpleOpOutcome, Bool) in
                let resolved: ResolvedEepromArchive
                switch eepromLookup.loadArchive(fallbackMessage: "No EEPROM archive found; click Read EEPROM first") {
                case .found(let archive):
                    resolved = archive
                case .missing(let message):
                    AppLogger.shared.error("calibration aborted: \(message)", category: "scan")
                    return (.aborted(message), false)
                }

                do {
                    let action = LinkSessionAction(
                        kind: "calibrate",
                        film: film.name,
                        base: effectiveBase.rawValue,
                        ir: ir,
                        ignoreLamp: ignoreLamp
                    )
                    let cal: CalResult = try context.withWarmLink(action: action) { link in
                        let logOut: ScanOut = { msg in context.appendLog(msg) }
                        let session = try SessionOps.setupSession(link, eeprom: resolved.eeprom, base: effectiveBase, ir: ir, timeoutMs: 2000, out: logOut)
                        let td = TeardownGuard(link: link, st: session.st, timeoutMs: 2000)
                        let calResult: Result<CalResult, ScanError>
                        do throws(ScanError) {
                            try Calib.lampWaitWithStop(link, st: session.st, timeoutMs: 2000, ignoreFault: ignoreLamp, who: "calibrate", stop: context.stopFlag, out: logOut)
                            let res = try Calib.scanCalibrateWithStop(link, session: session, timeoutMs: 2000, eepromDir: resolved.directory, film: film, force: true, stop: context.stopFlag, out: logOut)
                            calResult = .success(res)
                        } catch {
                            calResult = .failure(error)
                        }
                        _ = try? td.finish()
                        SessionOps.panel(link, st: session.st, word: PakonConstants.panelIdle, timeoutMs: 2000, out: logOut)
                        return (try calResult.get(), nil, nil)
                    }
                    let dt = Date().timeIntervalSince(t0)
                    AppLogger.shared.info(
                        String(format: "calibration succeeded in %.2fs gains=%@ offsets=%@ cur=%@ duty=%@",
                               dt, "\(cal.gain)", "\(cal.off)", "\(cal.cur)", "\(cal.duty)"),
                        category: "scan"
                    )
                    return (.succeeded(status: "Calibration saved", log: "Calibration saved (\(film.name) base \(effectiveBase.rawValue)\(ir ? "+IR" : ""))"), false)
                } catch {
                    let sawNoDevice = ScanError.isNoDevice(error)
                    AppLogger.shared.error("calibration failed: \(sawNoDevice ? "no scanner" : error.localizedDescription)", category: "scan")
                    return (.failed(prefix: "Calibration failed", message: error.localizedDescription), sawNoDevice)
                }
            },
            onFinish: { manager, outcome, sawNoDevice in
                switch outcome {
                case .aborted(let message):
                    manager.flushPendingLogs()
                    manager.setStatusText(message)
                case .succeeded(let status, let log):
                    if let log { manager.appendLog(log) }
                    manager.flushPendingLogs()
                    manager.setStatusText(status)
                case .failed(let prefix, let message):
                    manager.reportHardwareFailure(prefix: prefix, errorDescription: message)
                }
                manager.telemetry.setScanPhase(.idle)
                manager.operation = .idle
                manager.refreshCalibrationStatus(film: film, base: effectiveBase.rawValue, ir: ir)
                manager.finishOperationAndRefreshIfNeeded(forceRefresh: sawNoDevice)
            }
        )
    }

    public func stopActiveOperation() {
        stopFlag.value = true
        abortActiveImageStream()
        setStatusText("Stopping scanner...")
        AppLogger.shared.warn("stop requested for operation \(operation.rawValue)", category: "usb")
    }

    public func ejectFilm() {
        guard operation == .idle else { return }
        let eepromLookup = snapshotEepromLookup()
        let t0 = Date()
        AppLogger.shared.info("ejectFilm start", category: "usb")

        runHardwareOperation(
            HardwareOperationSpec(
                kind: .ejecting,
                initialStatus: "Ejecting film…",
                initialScanPhase: .ejecting,
                resetStopFlag: true,
                activityReason: "Pakon film eject"
            ),
            work: { context -> (SimpleOpOutcome, Bool) in
                let resolved: ResolvedEepromArchive
                switch eepromLookup.loadArchive(fallbackMessage: "No EEPROM archive available for eject") {
                case .found(let archive):
                    resolved = archive
                case .missing(let message):
                    AppLogger.shared.error("ejectFilm aborted: \(message)", category: "usb")
                    return (.aborted(message), false)
                }

                do {
                    let end: TransportEnd = try context.withWarmLink(action: LinkSessionAction(kind: "eject")) { link in
                        let end = try Transport.transport(link, eeprom: resolved.eeprom, eject: true, limitSeconds: 60.0, timeoutMs: 2000, stop: context.stopFlag) { msg in
                            context.appendLog(msg)
                        }
                        return (end, nil, nil)
                    }
                    let dt = Date().timeIntervalSince(t0)
                    AppLogger.shared.info(String(format: "ejectFilm finished in %.2fs: %@", dt, end.text), category: "usb")
                    return (.succeeded(status: "Eject: \(end.text)", log: nil), false)
                } catch {
                    let sawNoDevice = ScanError.isNoDevice(error)
                    AppLogger.shared.error("ejectFilm failed: \(sawNoDevice ? "no scanner" : error.localizedDescription)", category: "usb")
                    return (.failed(prefix: "Eject failed", message: error.localizedDescription), sawNoDevice)
                }
            },
            onFinish: { manager, outcome, sawNoDevice in
                switch outcome {
                case .aborted(let message):
                    manager.flushPendingLogs()
                    manager.setStatusText(message)
                case .succeeded(let status, let log):
                    if let log { manager.appendLog(log) }
                    manager.flushPendingLogs()
                    manager.setStatusText(status)
                case .failed(let prefix, let message):
                    manager.reportHardwareFailure(prefix: prefix, errorDescription: message)
                }
                manager.telemetry.setScanPhase(.idle)
                manager.operation = .idle
                manager.finishOperationAndRefreshIfNeeded(forceRefresh: sawNoDevice)
            }
        )
    }
}
